import AppKit
import SwiftUI
import ThermalCtlCore

@main
struct ThermalCtlApp: App {
    @StateObject private var model = ThermalCtlModel()

    var body: some Scene {
        Window("ThermalCtl", id: "main") {
            MainContentView(model: model)
                .frame(minWidth: 760, minHeight: 560)
        }
        .defaultSize(width: 880, height: 680)

        MenuBarExtra {
            MenuBarContent(model: model)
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
    }
}

private struct MenuBarContent: View {
    @ObservedObject var model: ThermalCtlModel
    @Environment(\.openWindow) private var openWindow

    private var canMutate: Bool {
        model.status.daemonConnected && model.status.authorized
    }

    var body: some View {
        Button("Open ThermalCtl") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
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
