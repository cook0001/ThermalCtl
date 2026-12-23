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
final class MenuBarState: ObservableObject {
    @Published var title: String = "-- RPM · --°C"
    @Published var summary: SummaryData?
    @Published var availableUpdateVersion: String?

    func update(from summary: SummaryData) {
        let rpmStr = summary.fans.first?.currentRpm.map(String.init) ?? "--"
        let tempStr = String(format: "%.0f°C", summary.controlTemp)
        let nextTitle = "\(rpmStr) RPM · \(tempStr)"
        if title != nextTitle {
            title = nextTitle
        }
        if self.summary != summary {
            self.summary = summary
        }
    }

    func update(from status: StatusData) {
        let summary = SummaryData(
            daemonConnected: status.daemonConnected,
            authorized: status.authorized,
            mode: status.mode,
            activeProfile: status.curve.activeProfile,
            powerSource: status.powerSource,
            lowPowerMode: status.lowPowerMode,
            sleepState: status.sleepState,
            autoProfileActive: status.power.autoProfileActive,
            controlTemp: status.temperatures.controlTemp,
            cpuTemp: status.temperatures.cpuTemp,
            gpuTemps: status.temperatures.gpuTemps,
            fans: status.fans,
            manualOverrides: status.manualOverrides,
            activeAlerts: status.activeAlerts
        )
        update(from: summary)
    }
}

private final class FallbackBackendHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var backend: AppleSMCBackend?

    func get() -> AppleSMCBackend {
        lock.lock()
        defer { lock.unlock() }
        if let existing = backend {
            return existing
        }
        let created = AppleSMCBackend()
        backend = created
        return created
    }
}

@MainActor
final class ThermalCtlModel: ObservableObject {
    @Published var status: StatusData
    @Published var localHistory: [HistorySample] = []
    @Published var errorMessage: String?
    @Published var selectedTab: AppTab = .dashboard {
        didSet {
            if selectedTab != oldValue && isMainWindowVisible {
                refresh()
            }
        }
    }

    @Published var availableUpdate: UpdateRelease?
    @Published var updateBannerDismissed: Bool = false
    @Published var updateStatusMessage: String?
    @Published var updateError: String?
    @Published var isCheckingUpdates: Bool = false
    @Published var isDownloadingUpdate: Bool = false
    @Published var autoCheckUpdatesEnabled: Bool {
        didSet {
            updatePrefs.autoCheckEnabled = autoCheckUpdatesEnabled
            if autoCheckUpdatesEnabled {
                maybeRunAutoUpdateCheck()
            }
        }
    }
    @Published var lastUpdateCheck: Date?

    let currentVersion: String = AppVersion.currentAppVersion()
    let menuBarState = MenuBarState()

    private let client = UnixIPCClient()
    private let updateClient = GitHubUpdateClient()
    private let updatePrefs = UpdatePreferences()
    private let fallbackHolder = FallbackBackendHolder()
    private let workerQueue = DispatchQueue(label: "com.cook0001.thermalctl.ui", qos: .utility)
    private var timer: Timer?
    private var pollInFlight = false

    private var isMainWindowVisible = false
    private var isSystemSleeping = false
    private var isDisplayAsleep = false
    private var isScreenLocked = false
    private var observers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []

    init() {
        self.autoCheckUpdatesEnabled = updatePrefs.autoCheckEnabled
        self.lastUpdateCheck = updatePrefs.lastCheckedAt
        let initial = client.getStatus(
            includeSensors: false,
            includeHistory: false,
            includeConflicts: true,
            fallbackHardware: nil
        )
        self.status = initial
        menuBarState.update(from: initial)
        appendLocalHistory(from: initial)
        registerLifecycleObservers()
        reschedulePolling()
        maybeRunAutoUpdateCheck()
    }

    deinit {
        timer?.invalidate()
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        for obs in distributedObservers {
            DistributedNotificationCenter.default().removeObserver(obs)
        }
    }

    var effectiveHistory: [HistorySample] {
        status.history.isEmpty ? localHistory : status.history
    }

    var primaryFan: FanStatus? {
        status.fans.first
    }

    func setMainWindowVisible(_ visible: Bool) {
        guard isMainWindowVisible != visible else { return }
        isMainWindowVisible = visible
        reschedulePolling()
        if visible && !isPaused {
            refresh()
        }
    }

    private var isPaused: Bool {
        isSystemSleeping || isDisplayAsleep || isScreenLocked
    }

    private var isOnBatteryOrLowPower: Bool {
        status.powerSource == "battery" || status.lowPowerMode || ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private func currentPollingInterval() -> TimeInterval? {
        if isPaused {
            return nil
        }
        if isMainWindowVisible {
            return isOnBatteryOrLowPower ? 2.0 : 1.0
        }
        return isOnBatteryOrLowPower ? 5.0 : 3.0
    }

    private func reschedulePolling() {
        timer?.invalidate()
        timer = nil
        guard let interval = currentPollingInterval() else { return }
        let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
        t.tolerance = isMainWindowVisible ? (interval * 0.25) : 1.0
        timer = t
    }

    private func registerLifecycleObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isSystemSleeping = true
                self?.reschedulePolling()
            }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isSystemSleeping = false
                self?.reschedulePolling()
                self?.refresh()
            }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplayAsleep = true
                self?.reschedulePolling()
            }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplayAsleep = false
                self?.reschedulePolling()
                self?.refresh()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reschedulePolling()
                self?.refresh()
            }
        })

        let dnc = DistributedNotificationCenter.default()
        distributedObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isScreenLocked = true
                self?.reschedulePolling()
            }
        })
        distributedObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isScreenLocked = false
                self?.reschedulePolling()
                self?.refresh()
            }
        })
    }

    func refresh() {
        guard !pollInFlight, !isPaused else { return }
        pollInFlight = true
        let client = self.client
        let windowVisible = isMainWindowVisible
        let tab = selectedTab
        let prevPower = isOnBatteryOrLowPower
        let daemonConnectedHint = status.daemonConnected
        let holder = self.fallbackHolder
        workerQueue.async { [weak self] in
            guard let self else { return }
            let fb: HardwareBackend? = daemonConnectedHint ? nil : holder.get()
            if windowVisible {
                let next = client.getStatus(
                    includeSensors: tab == .sensors,
                    includeHistory: tab == .telemetry,
                    includeConflicts: tab == .dashboard,
                    fallbackHardware: fb
                )
                DispatchQueue.main.async {
                    self.pollInFlight = false
                    self.status = next
                    self.menuBarState.update(from: next)
                    self.appendLocalHistory(from: next)
                    if self.isOnBatteryOrLowPower != prevPower {
                        self.reschedulePolling()
                    }
                    self.maybeRunAutoUpdateCheck()
                }
            } else {
                let summary = client.getSummary(fallbackHardware: fb)
                DispatchQueue.main.async {
                    self.pollInFlight = false
                    self.menuBarState.update(from: summary)
                    let nextPower = (summary.powerSource == "battery" || summary.lowPowerMode || ProcessInfo.processInfo.isLowPowerModeEnabled)
                    if nextPower != prevPower {
                        self.reschedulePolling()
                    }
                    self.maybeRunAutoUpdateCheck()
                }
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
        let tab = selectedTab
        let holder = self.fallbackHolder
        let daemonConnectedHint = status.daemonConnected
        workerQueue.async { [weak self] in
            let ok = work(client)
            let err = ok ? nil : (client.lastError ?? "Control request failed")
            let fb: HardwareBackend? = daemonConnectedHint ? nil : holder.get()
            let next = client.getStatus(
                includeSensors: tab == .sensors,
                includeHistory: tab == .telemetry,
                includeConflicts: true,
                fallbackHardware: fb
            )
            DispatchQueue.main.async {
                guard let self else { return }
                self.errorMessage = err
                self.status = next
                self.menuBarState.update(from: next)
                self.appendLocalHistory(from: next)
                self.reschedulePolling()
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

    func setTuning(_ tuning: TuningConfig, alerts: AlertsConfig, power: PowerConfig? = nil) {
        mutate { client in
            let ok1 = client.setTuning(tuning)
            let ok2 = client.setAlerts(alerts)
            let ok3 = power.map { client.setPower($0) } ?? true
            return ok1 && ok2 && ok3
        }
    }

    func setPower(_ power: PowerConfig) {
        mutate { $0.setPower(power) }
    }

    func setManualPercent(fanId: String, percent: Double) {
        mutate { $0.setManualPercent(fanId: fanId, percent: percent) }
    }

    func resetAuto() {
        mutate { $0.resetAuto() }
    }

    func maybeRunAutoUpdateCheck() {
        guard !isPaused, !isCheckingUpdates, updatePrefs.shouldRunAutoCheck() else { return }
        checkForUpdates(userInitiated: false)
    }

    func checkForUpdates(userInitiated: Bool) {
        guard !isCheckingUpdates else { return }
        if !userInitiated && isPaused { return }
        isCheckingUpdates = true
        updateError = nil
        if userInitiated {
            updateStatusMessage = "Checking GitHub Releases..."
        }
        let ver = currentVersion
        let client = self.updateClient
        Task { [weak self] in
            let result = await client.checkForUpdates(currentVersion: ver)
            await MainActor.run {
                guard let self else { return }
                self.isCheckingUpdates = false
                let now = Date()
                self.updatePrefs.lastCheckedAt = now
                self.lastUpdateCheck = now

                switch result {
                case .upToDate(let current):
                    self.availableUpdate = nil
                    self.menuBarState.availableUpdateVersion = nil
                    self.updateStatusMessage = "Up to date (v\(current))"
                case .updateAvailable(let release):
                    if !userInitiated && self.updatePrefs.skippedVersion == release.version {
                        self.updateStatusMessage = nil
                        return
                    }
                    self.availableUpdate = release
                    self.updateBannerDismissed = false
                    self.menuBarState.availableUpdateVersion = release.version
                    self.updateStatusMessage = "Update available: v\(release.version)"
                case .failed(let msg):
                    if userInitiated {
                        self.updateError = "Update check failed: \(msg)"
                        self.updateStatusMessage = nil
                    }
                }
            }
        }
    }

    func skipAvailableUpdate() {
        guard let release = availableUpdate else { return }
        updatePrefs.skippedVersion = release.version
        availableUpdate = nil
        menuBarState.availableUpdateVersion = nil
        updateBannerDismissed = true
        updateStatusMessage = "Skipped v\(release.version)"
    }

    func dismissUpdateBanner() {
        updateBannerDismissed = true
    }

    func openReleasePage() {
        let url = availableUpdate?.htmlURL
            ?? URL(string: "https://github.com/cook0001/ThermalCtl/releases")!
        NSWorkspace.shared.open(url)
    }

    func downloadAndInstallUpdate() {
        guard let release = availableUpdate, !isDownloadingUpdate else { return }
        isDownloadingUpdate = true
        updateError = nil
        updateStatusMessage = "Downloading and verifying ThermalCtl v\(release.version)..."
        let client = self.updateClient
        Task { [weak self] in
            do {
                let pkgURL = try await client.downloadAndVerifyPackage(release: release)
                await MainActor.run {
                    guard let self else { return }
                    self.isDownloadingUpdate = false
                    self.updateStatusMessage = "Verified v\(release.version). Opening macOS Installer..."
                    NSWorkspace.shared.open(pkgURL)
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.isDownloadingUpdate = false
                    self.updateError = error.localizedDescription
                    self.updateStatusMessage = nil
                }
            }
        }
    }
}
