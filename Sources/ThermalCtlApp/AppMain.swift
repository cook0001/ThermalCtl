import AppKit
import SwiftUI
import ThermalCtlCore

@main
struct ThermalCtlApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = ThermalCtlModel()

    var body: some Scene {
        Window("ThermalCtl", id: "main") {
            MainContentView(model: model, appDelegate: appDelegate)
                .frame(minWidth: 760, minHeight: 560)
        }
        .defaultSize(width: 880, height: 680)

        MenuBarExtra {
            MenuBarContent(model: model, appDelegate: appDelegate)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "fanblades")
                Text(model.menuBarTitle)
                    .monospacedDigit()
            }
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct MainContentView: View {
    @ObservedObject var model: ThermalCtlModel
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            List(AppTab.allCases, selection: $model.selectedTab) { tab in
                Label(tab.rawValue, systemImage: tab.iconName)
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 220)
        } detail: {
            Group {
                switch model.selectedTab {
                case .dashboard:
                    DashboardView(model: model)
                case .curve:
                    CurveEditorView(model: model)
                case .telemetry:
                    TelemetryView(model: model)
                case .tuning:
                    TuningView(model: model)
                case .sensors:
                    SensorsView(model: model)
                }
            }
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button {
                        model.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("Refresh metrics")
                }
            }
        }
        .onAppear {
            appDelegate.setOpenMainWindowAction { openWindow(id: "main") }
        }
        .background(
            WindowLifecycleBridge { window in
                appDelegate.registerMainWindow(window)
            }
        )
    }
}

private struct MenuBarContent: View {
    @ObservedObject var model: ThermalCtlModel
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    private var canMutate: Bool {
        model.status.daemonConnected && model.status.authorized
    }

    var body: some View {
        Button("Open ThermalCtl") {
            appDelegate.setOpenMainWindowAction { openWindow(id: "main") }
            appDelegate.showMainWindow()
        }

        Divider()

        if let fan = model.primaryFan {
            Text("Fan: \(fan.currentRpm.map(String.init) ?? "--") RPM (\(Int(fan.percent.rounded()))%)")
        } else {
            Text("Fan: None detected")
        }
        Text(String(format: "CPU: %.1f °C · Control: %.1f °C", model.status.temperatures.cpuTemp, model.status.temperatures.controlTemp))
        ForEach(model.status.temperatures.gpuTemps) { gpu in
            Text(String(format: "%@: %.1f °C", gpu.name, gpu.temp))
        }
        Text("Daemon: \(model.status.daemonConnected ? "Active (\(model.status.mode))" : "Read-Only")")

        Divider()

        ForEach(FanProfile.validNames, id: \.self) { name in
            let isSelected = model.status.curve.activeProfile == name && model.status.manualOverrides.isEmpty
            Button {
                model.setProfile(name)
            } label: {
                if isSelected {
                    Label(displayName(name), systemImage: "checkmark")
                } else {
                    Text(displayName(name))
                }
            }
            .disabled(!canMutate)
        }

        Divider()

        Button("Quit ThermalCtl") {
            NSApp.terminate(nil)
        }
    }

    private func displayName(_ key: String) -> String {
        switch key {
        case "firmware": return "Firmware Auto"
        case "maximum": return "Maximum (100%)"
        case "custom": return "Custom Curve"
        default: return key.capitalized
        }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private weak var mainWindow: NSWindow?
    private var observedWindowID: ObjectIdentifier?
    private var closeObserver: NSObjectProtocol?
    private var openMainWindowAction: (() -> Void)?
    private var pendingActivation = false

    func setOpenMainWindowAction(_ action: @escaping () -> Void) {
        openMainWindowAction = action
    }

    func registerMainWindow(_ window: NSWindow) {
        mainWindow = window
        let id = ObjectIdentifier(window)
        if observedWindowID != id {
            if let closeObserver {
                NotificationCenter.default.removeObserver(closeObserver)
            }
            observedWindowID = id
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleMainWindowClosed()
                }
            }
        }

        if pendingActivation {
            pendingActivation = false
            ensureRegularPolicy()
            bringMainWindowToFront(window)
        } else if window.isVisible {
            ensureRegularPolicy()
        }
    }

    func showMainWindow() {
        pendingActivation = true
        ensureRegularPolicy()

        if let openMainWindowAction {
            openMainWindowAction()
        } else if let window = mainWindow {
            bringMainWindowToFront(window)
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let window = self.mainWindow {
                self.pendingActivation = false
                self.bringMainWindowToFront(window)
            } else {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private func ensureRegularPolicy() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
    }

    private func bringMainWindowToFront(_ window: NSWindow) {
        if NSApp.isHidden {
            NSApp.unhide(nil)
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func handleMainWindowClosed() {
        // Defer one runloop turn so AppKit finishes ordering out the closing window
        // before switching to accessory mode.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.pendingActivation else { return }
            let stillOpen = self.mainWindow.map { $0.isVisible || $0.isMiniaturized } ?? false
            guard !stillOpen else { return }
            if NSApp.activationPolicy() != .accessory {
                if NSApp.isActive {
                    NSApp.hide(nil)
                }
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if mainWindow?.isVisible != true {
            showMainWindow()
            return false
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
            self.closeObserver = nil
        }
    }
}

private struct WindowLifecycleBridge: NSViewRepresentable {
    let onWindowAttached: (NSWindow) -> Void

    func makeNSView(context: Context) -> WindowObserverView {
        let view = WindowObserverView()
        view.onWindowAttached = onWindowAttached
        return view
    }

    func updateNSView(_ nsView: WindowObserverView, context: Context) {
        nsView.onWindowAttached = onWindowAttached
        nsView.notifyIfWindowChanged()
    }
}

private final class WindowObserverView: NSView {
    var onWindowAttached: ((NSWindow) -> Void)?
    private var lastWindowID: ObjectIdentifier?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        notifyIfWindowChanged()
    }

    func notifyIfWindowChanged() {
        guard let window else {
            lastWindowID = nil
            return
        }
        let id = ObjectIdentifier(window)
        guard id != lastWindowID else { return }
        lastWindowID = id
        onWindowAttached?(window)
    }
}
