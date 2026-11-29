import Foundation
import SwiftUI
import ThermalCtlCore

enum AppTab: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard"
    case curve = "Curve"
    case telemetry = "Telemetry"
    case tuning = "Tuning"
    case sensors = "Sensors"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.bottom.50percent"
        case .curve: return "chart.xyaxis.line"
        case .telemetry: return "waveform.path.ecg"
        case .tuning: return "slider.horizontal.3"
        case .sensors: return "cpu"
        }
    }
}

@MainActor
final class ThermalCtlModel: ObservableObject {
    @Published var status: StatusData
    @Published var localHistory: [HistorySample] = []
    @Published var errorMessage: String?
    @Published var selectedTab: AppTab = .dashboard

    private let client = UnixIPCClient()
    private let fallbackBackend = AppleSMCBackend()
    private let workerQueue = DispatchQueue(label: "com.cook0001.thermalctl.ui", qos: .utility)
    private var timer: Timer?
    private var pollInFlight = false

    init() {
        let initial = client.getStatus(fallbackHardware: fallbackBackend)
        self.status = initial
        appendLocalHistory(from: initial)
        startPolling()
    }

    var effectiveHistory: [HistorySample] {
        status.history.isEmpty ? localHistory : status.history
    }

    var primaryFan: FanStatus? {
        status.fans.first
    }

    var menuBarTitle: String {
        let rpmStr = primaryFan?.currentRpm.map { "\($0)" } ?? "--"
        let tempStr = String(format: "%.0f°C", status.temperatures.controlTemp)
        return "\(rpmStr) RPM · \(tempStr)"
    }

    private func startPolling() {
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    func refresh() {
        guard !pollInFlight else { return }
        pollInFlight = true
        let client = self.client
        let backend = self.fallbackBackend
        workerQueue.async { [weak self] in
            let next = client.getStatus(fallbackHardware: backend)
            DispatchQueue.main.async {
                guard let self else { return }
                self.pollInFlight = false
                self.status = next
                self.appendLocalHistory(from: next)
            }
        }
    }

    private func appendLocalHistory(from s: StatusData) {
        guard s.history.isEmpty else { return }
        let sample = HistorySample(
            t: Int(Date().timeIntervalSince1970),
            cpu: s.temperatures.cpuTemp,
            gpu1: s.temperatures.gpuTemps.count > 0 ? s.temperatures.gpuTemps[0].temp : nil,
            gpu2: s.temperatures.gpuTemps.count > 1 ? s.temperatures.gpuTemps[1].temp : nil,
            ctrl: s.temperatures.controlTemp,
            rpm: s.fans.first?.currentRpm ?? 0,
            targetPct: s.calculatedTargetPct
        )
        localHistory.append(sample)
        if localHistory.count > 60 {
            localHistory.removeFirst(localHistory.count - 60)
        }
    }

    private func mutate(_ work: @escaping (UnixIPCClient) -> Bool) {
        let client = self.client
        let backend = self.fallbackBackend
        workerQueue.async { [weak self] in
            let ok = work(client)
            let err = ok ? nil : (client.lastError ?? "Control request failed")
            let next = client.getStatus(fallbackHardware: backend)
            DispatchQueue.main.async {
                guard let self else { return }
                self.errorMessage = err
                self.status = next
                self.appendLocalHistory(from: next)
            }
        }
    }

    func setProfile(_ name: String) {
        mutate { $0.setProfile(name) }
    }

    func setSensorSource(_ source: String) {
        mutate { $0.setSensorSource(source) }
    }

    func setCustomCurve(_ points: [CurvePoint]) {
        mutate { $0.setCustomCurve(points) }
    }

    func setTuning(_ tuning: TuningConfig, alerts: AlertsConfig) {
        mutate { client in
            let ok1 = client.setTuning(tuning)
            let ok2 = client.setAlerts(alerts)
            return ok1 && ok2
        }
    }

    func setManualPercent(fanId: String, percent: Double) {
        mutate { $0.setManualPercent(fanId: fanId, percent: percent) }
    }

    func resetAuto() {
        mutate { $0.resetAuto() }
    }
}
