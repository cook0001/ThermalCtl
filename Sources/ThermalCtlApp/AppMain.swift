// SPDX-License-Identifier: CPAL-1.0
// Copyright (c) 2026 Daniel Cook (cook0001), d/b/a PatchCraft. All Rights Reserved.
//
// The contents of this file are subject to the Common Public Attribution License
// Version 1.0 (the "License"); you may not use this file except in compliance
// with the License. You may obtain a copy of the License at
// https://opensource.org/license/CPAL-1.0. The License is based on the Mozilla
// Public License Version 1.1 but Sections 14 and 15 have been added to cover use
// of software over a computer network and provide for limited attribution for
// the Original Developer. In addition, Exhibit A has been modified to be
// consistent with Exhibit B.
//
// Software distributed under the License is distributed on an "AS IS" basis,
// WITHOUT WARRANTY OF ANY KIND, either express or implied. See the License for
// the specific language governing rights and limitations under the License.
//
// The Original Code is ThermalCtl.
// The Initial Developer of the Original Code is Daniel Cook (cook0001).
// Commercial dual-licensing is available at https://patchcraft.dev/licensing/.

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
            MenuBarContent(
                state: model.menuBarState,
                appDelegate: appDelegate,
                onSelectProfile: { model.setProfile($0) },
                onCheckUpdates: {
                    model.checkForUpdates(userInitiated: true)
                    appDelegate.showMainWindow()
                }
            )
        } label: {
            MenuBarLabel(state: model.menuBarState.labelState)
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct MenuBarLabel: View {
    @ObservedObject var state: MenuBarLabelState

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "fanblades")
            Text(state.title)
                .monospacedDigit()
        }
    }
}

private struct MainContentView: View {
    @ObservedObject var model: ThermalCtlModel
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var selectedTab: AppTab = .dashboard

    var body: some View {
        NavigationSplitView {
            List(AppTab.allCases, selection: $selectedTab) { tab in
                Label(tab.rawValue, systemImage: tab.iconName)
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 220)
        } detail: {
            Group {
                switch selectedTab {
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
        .onChange(of: selectedTab) { next in
            model.setSelectedTab(next)
        }
        .onAppear {
            model.setSelectedTab(selectedTab)
            appDelegate.setOpenMainWindowAction { openWindow(id: "main") }
            appDelegate.setVisibilityChangeHandler { [weak model] visible in
                model?.setMainWindowVisible(visible)
            }
        }
        .onDisappear {
            model.setMainWindowVisible(false)
        }
        .background(
            WindowLifecycleBridge { window in
                appDelegate.registerMainWindow(window)
            }
        )
    }
}

private struct MenuBarContent: View {
    @ObservedObject var state: MenuBarState
    let appDelegate: AppDelegate
    let onSelectProfile: (String) -> Void
    let onCheckUpdates: () -> Void
    @Environment(\.openWindow) private var openWindow

    private var summary: SummaryData? {
        state.summary
    }

    private var canMutate: Bool {
        (summary?.daemonConnected ?? false) && (summary?.authorized ?? false)
    }

    var body: some View {
        Button("Open ThermalCtl") {
            appDelegate.setOpenMainWindowAction { openWindow(id: "main") }
            appDelegate.showMainWindow()
        }

        Divider()

        if let fan = summary?.fans.first {
            Text("Fan: \(fan.currentRpm.map(String.init) ?? "--") RPM (\(Int(fan.percent.rounded()))%)")
        } else {
            Text("Fan: None detected")
        }
        if let s = summary {
            Text(String(format: "CPU: %.1f °C · Control: %.1f °C", s.cpuTemp, s.controlTemp))
            ForEach(s.gpuTemps) { gpu in
                Text(String(format: "%@: %.1f °C", gpu.name, gpu.temp))
            }
            let powerTag = s.powerSource == "battery" ? "Battery" : "AC"
            Text("Daemon: \(s.daemonConnected ? "Active (\(s.mode) · \(powerTag))" : "Read-Only")")
        } else {
            Text("CPU: -- °C · Control: -- °C")
            Text("Daemon: Connecting...")
        }

        Divider()

        ForEach(FanProfile.validNames, id: \.self) { name in
            let isSelected = (summary?.activeProfile == name) && (summary?.manualOverrides.isEmpty ?? true)
            Button {
                onSelectProfile(name)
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

        Button(state.availableUpdateVersion.map { "Update Available (v\($0))..." } ?? "Check for Updates...") {
            appDelegate.setOpenMainWindowAction { openWindow(id: "main") }
            onCheckUpdates()
        }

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
    private var windowObservers: [NSObjectProtocol] = []
    private var openMainWindowAction: (() -> Void)?
    private var visibilityChangeHandler: ((Bool) -> Void)?
    private var pendingActivation = false

    func setOpenMainWindowAction(_ action: @escaping () -> Void) {
        openMainWindowAction = action
    }

    func setVisibilityChangeHandler(_ handler: @escaping (Bool) -> Void) {
        visibilityChangeHandler = handler
        if let mainWindow {
            let visible = mainWindow.isVisible && !mainWindow.isMiniaturized && mainWindow.occlusionState.contains(.visible)
            handler(visible)
        }
    }

    func registerMainWindow(_ window: NSWindow) {
        mainWindow = window
        let id = ObjectIdentifier(window)
        if observedWindowID != id {
            for obs in windowObservers {
                NotificationCenter.default.removeObserver(obs)
            }
            windowObservers.removeAll()
            observedWindowID = id

            let nc = NotificationCenter.default
            windowObservers.append(nc.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleMainWindowClosed()
                }
            })
            for name in [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.willMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
            ] {
                windowObservers.append(nc.addObserver(
                    forName: name,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.updateWindowVisibility()
                    }
                })
            }
        }

        if pendingActivation {
            pendingActivation = false
            ensureRegularPolicy()
            bringMainWindowToFront(window)
        } else if window.isVisible {
            ensureRegularPolicy()
        }
        updateWindowVisibility()
    }

    private func updateWindowVisibility() {
        guard let window = mainWindow else {
            visibilityChangeHandler?(false)
            return
        }
        let visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        visibilityChangeHandler?(visible)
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
        visibilityChangeHandler?(false)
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
        for obs in windowObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        windowObservers.removeAll()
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
        let callback = onWindowAttached
        DispatchQueue.main.async { [weak window] in
            guard let window else { return }
            callback?(window)
        }
    }
}
