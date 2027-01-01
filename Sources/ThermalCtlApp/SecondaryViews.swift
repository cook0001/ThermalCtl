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

import Charts
import ThermalCtlCore
import SwiftUI

struct TelemetryView: View {
    @ObservedObject var model: ThermalCtlModel

    private var history: [HistorySample] { model.effectiveHistory }
    private var minRpm: Int { model.primaryFan?.minRpm ?? 790 }
    private var maxRpm: Int { model.primaryFan?.maxRpm ?? 1900 }

    private var peakTemp: Double {
        let vals = history.flatMap { sample -> [Double] in
            [sample.cpu, sample.gpu1 ?? 0, sample.gpu2 ?? 0].filter { $0 > 0 }
        }
        return vals.max() ?? model.status.temperatures.controlTemp
    }

    private var avgRpm: Int {
        let rpms = history.map(\.rpm).filter { $0 > 0 }
        guard !rpms.isEmpty else { return model.primaryFan?.currentRpm ?? 0 }
        return Int((Double(rpms.reduce(0, +)) / Double(rpms.count)).rounded())
    }

    private var historySpanLabel: String {
        guard let first = history.first, let last = history.last, last.t > first.t else {
            return "Recent"
        }
        let span = last.t - first.t
        if span >= 120 {
            let mins = span / 60
            let secs = span % 60
            return secs > 0 ? "Last \(mins)m \(secs)s" : "Last \(mins)m"
        }
        return "Last \(span)s"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                StatusBanner(model: model)

                SectionCard(
                    title: "Rolling Telemetry (\(historySpanLabel))",
                    subtitle: "Live CPU, GPU, and primary fan speed history (\(history.count) samples)"
                ) {
                    legendRow
                    telemetryChart
                        .frame(height: 250)
                }

                SectionCard(title: "Window Summary (\(historySpanLabel))") {
                    VStack(spacing: 10) {
                        HStack {
                            Text("Peak Temperature")
                            Spacer()
                            TempBadge(temp: peakTemp)
                        }
                        Divider()
                        HStack {
                            Text("Average Fan Speed")
                            Spacer()
                            Text(avgRpm > 0 ? "\(avgRpm) RPM" : "-- RPM")
                                .font(.callout.monospacedDigit().weight(.semibold))
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    private var legendRow: some View {
        let temps = model.status.temperatures
        let rpm = model.primaryFan?.currentRpm

        return HStack(spacing: 16) {
            Label(String(format: "CPU %.1f °C", temps.cpuTemp), systemImage: "circle.fill")
                .foregroundStyle(Color.accentColor)
            if temps.gpuTemps.count > 0 {
                Label(String(format: "GPU 1 %.1f °C", temps.gpuTemps[0].temp), systemImage: "circle.fill")
                    .foregroundStyle(Color.orange)
            }
            if temps.gpuTemps.count > 1 {
                Label(String(format: "GPU 2 %.1f °C", temps.gpuTemps[1].temp), systemImage: "circle.fill")
                    .foregroundStyle(Color.purple)
            }
            Label(rpm.map { "Fan \($0) RPM" } ?? "Fan -- RPM", systemImage: "circle.fill")
                .foregroundStyle(Color.green)
        }
        .font(.caption.monospacedDigit())
    }

    private var telemetryChart: some View {
        Chart {
            ForEach(Array(history.enumerated()), id: \.offset) { idx, sample in
                if sample.cpu > 0 {
                    LineMark(
                        x: .value("Sample", idx),
                        y: .value("Value", sample.cpu),
                        series: .value("Series", "CPU")
                    )
                    .foregroundStyle(Color.accentColor)
                    .lineStyle(StrokeStyle(lineWidth: 2.2))
                }
                if let g1 = sample.gpu1, g1 > 0 {
                    LineMark(
                        x: .value("Sample", idx),
                        y: .value("Value", g1),
                        series: .value("Series", "GPU 1")
                    )
                    .foregroundStyle(Color.orange)
                    .lineStyle(StrokeStyle(lineWidth: 1.8))
                }
                if let g2 = sample.gpu2, g2 > 0 {
                    LineMark(
                        x: .value("Sample", idx),
                        y: .value("Value", g2),
                        series: .value("Series", "GPU 2")
                    )
                    .foregroundStyle(Color.purple)
                    .lineStyle(StrokeStyle(lineWidth: 1.8))
                }
                if sample.rpm > 0 {
                    let scaled = 20.0 + (rpmToPercent(Double(sample.rpm), minRpm: minRpm, maxRpm: maxRpm) / 100.0) * 80.0
                    LineMark(
                        x: .value("Sample", idx),
                        y: .value("Value", scaled),
                        series: .value("Series", "Fan")
                    )
                    .foregroundStyle(Color.green.opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 1.6, dash: [5, 4]))
                }
            }
        }
        .chartYScale(domain: 20...100)
        .chartXAxis(.hidden)
        .chartYAxisLabel("°C (Fan dashed 0–100%)")
    }
}

struct TuningView: View {
    @ObservedObject var model: ThermalCtlModel
    @State private var deadband: Double = 2.0
    @State private var stepDownRate: Double = 3.0
    @State private var smoothingWindow: Int = 2
    @State private var alertsEnabled: Bool = true
    @State private var critTemp: Double = 84.0
    @State private var stallRpm: Int = 250
    @State private var batteryAutoProfile: Bool = false
    @State private var batteryProfile: String = "quiet"
    @State private var loadedSignature: String = ""

    private var canMutate: Bool {
        model.status.daemonConnected && model.status.authorized
    }

    private var remoteSettingsSignature: String {
        let t = model.status.curve.tuning
        let a = model.status.alerts
        let p = model.status.power
        return "\(t.hysteresisDeadband)|\(t.stepDownRate)|\(t.smoothingWindowSec)|\(a.enabled)|\(a.critTempThreshold)|\(a.fanStallRpm)|\(p.batteryAutoProfileEnabled)|\(p.batteryProfile)"
    }

    private var localSettingsSignature: String {
        "\(deadband)|\(stepDownRate)|\(smoothingWindow)|\(alertsEnabled)|\(critTemp)|\(stallRpm)|\(batteryAutoProfile)|\(batteryProfile)"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                StatusBanner(model: model)

                SectionCard(
                    title: "Acoustic Smoothing and Hysteresis",
                    subtitle: "Prevent rapid fan pulsing during short thermal spikes"
                ) {
                    VStack(spacing: 12) {
                        HStack {
                            VStack(alignment: .leading) {
                                Text("Hysteresis Deadband")
                                Text("Required temperature drop before ramping down").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Stepper(value: $deadband, in: 0.0...10.0, step: 0.5) {
                                Text(String(format: "%.1f °C", deadband)).monospacedDigit()
                            }
                        }
                        Divider()
                        HStack {
                            VStack(alignment: .leading) {
                                Text("Ramp-Down Limit")
                                Text("Maximum effort decrease per second").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Stepper(value: $stepDownRate, in: 0.5...25.0, step: 0.5) {
                                Text(String(format: "%.1f %%/s", stepDownRate)).monospacedDigit()
                            }
                        }
                        Divider()
                        HStack {
                            VStack(alignment: .leading) {
                                Text("Spike Smoothing Window")
                                Text("Rolling moving-average window").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Stepper(value: $smoothingWindow, in: 1...10, step: 1) {
                                Text("\(smoothingWindow) s").monospacedDigit()
                            }
                        }
                    }
                }

                SectionCard(
                    title: "Safety Alarms and Protection",
                    subtitle: "Hardware override and mechanical stall monitoring"
                ) {
                    VStack(spacing: 12) {
                        Toggle("Enable Safety Alerts", isOn: $alertsEnabled)
                        Divider()
                        HStack {
                            VStack(alignment: .leading) {
                                Text("Critical Override Temperature")
                                Text("Forces all fans to 100% regardless of active mode").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Stepper(value: $critTemp, in: 70...100, step: 1) {
                                Text(String(format: "%.0f °C", critTemp)).monospacedDigit()
                            }
                        }
                        Divider()
                        HStack {
                            VStack(alignment: .leading) {
                                Text("Fan Stall Threshold")
                                Text("Warns if tachometer falls below threshold while commanded higher").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Stepper(value: $stallRpm, in: 0...1000, step: 25) {
                                Text("\(stallRpm) RPM").monospacedDigit()
                            }
                        }
                    }
                }

                SectionCard(
                    title: "Laptop Power",
                    subtitle: "Power source: \(model.status.powerSource == "battery" ? "Battery" : "AC Power")\(model.status.lowPowerMode ? " · Low Power Mode" : "")"
                ) {
                    VStack(spacing: 12) {
                        Toggle("Switch Profile on Battery", isOn: $batteryAutoProfile)
                        Divider()
                        HStack {
                            VStack(alignment: .leading) {
                                Text("Battery Profile")
                                Text("Automatically applied when running on battery; restores \(model.status.power.acProfile) on AC").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("Battery Profile", selection: $batteryProfile) {
                                ForEach(FanProfile.validNames, id: \.self) { name in
                                    Text(name == "firmware" ? "Firmware Auto" : name.capitalized).tag(name)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 180)
                            .disabled(!batteryAutoProfile)
                        }

                        HStack {
                            Spacer()
                            Button("Apply Settings") {
                                loadedSignature = localSettingsSignature
                                model.setTuning(
                                    TuningConfig(
                                        hysteresisDeadband: deadband,
                                        stepDownRate: stepDownRate,
                                        smoothingWindowSec: smoothingWindow
                                    ),
                                    alerts: AlertsConfig(
                                        enabled: alertsEnabled,
                                        critTempThreshold: critTemp,
                                        fanStallRpm: stallRpm
                                    ),
                                    power: PowerConfig(
                                        batteryAutoProfileEnabled: batteryAutoProfile,
                                        batteryProfile: batteryProfile
                                    )
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!canMutate)
                        }
                        .padding(.top, 4)
                    }
                }

                SectionCard(
                    title: "Software Updates",
                    subtitle: "Current version v\(model.currentVersion) · Stable releases via GitHub"
                ) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("Check for Updates Automatically", isOn: $model.autoCheckUpdatesEnabled)
                        Text("Opt-in background check runs at most once every 24 hours while awake. Updates are never installed automatically.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Divider()

                        HStack(spacing: 10) {
                            Button(model.isCheckingUpdates ? "Checking..." : "Check for Updates") {
                                model.checkForUpdates(userInitiated: true)
                            }
                            .disabled(model.isCheckingUpdates || model.isDownloadingUpdate)

                            if let rel = model.availableUpdate {
                                if rel.pkgDownloadURL != nil {
                                    Button(model.isDownloadingUpdate ? "Verifying..." : "Download & Install v\(rel.version)") {
                                        model.downloadAndInstallUpdate()
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(model.isDownloadingUpdate)
                                }
                                Button("Release Notes") {
                                    model.openReleasePage()
                                }
                            }

                            Spacer()

                            if let statusMsg = model.updateStatusMessage {
                                Text(statusMsg)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if let checkedAt = model.lastUpdateCheck {
                                Text("Last checked \(checkedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                SectionCard(title: "macOS LaunchDaemon", subtitle: "Root privileges are required to write AppleSMC fan keys") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.status.daemonConnected ? "Status: Connected to thermalctld" : "Status: Not connected")
                            .font(.callout.weight(.medium))
                        Text("Install: sudo ./scripts/install-daemon.sh")
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        Text("Uninstall: sudo ./scripts/uninstall-daemon.sh")
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(20)
        }
        .onAppear {
            syncFromStatus(force: loadedSignature.isEmpty)
        }
        .onChange(of: remoteSettingsSignature) { _ in
            syncFromStatus(force: false)
        }
    }

    private func syncFromStatus(force: Bool) {
        let sig = remoteSettingsSignature
        let hasLocalEdits = !loadedSignature.isEmpty && (localSettingsSignature != loadedSignature)
        guard force || (!hasLocalEdits && sig != loadedSignature) else { return }
        loadedSignature = sig
        let t = model.status.curve.tuning
        deadband = t.hysteresisDeadband
        stepDownRate = t.stepDownRate
        smoothingWindow = t.smoothingWindowSec
        let a = model.status.alerts
        alertsEnabled = a.enabled
        critTemp = a.critTempThreshold
        stallRpm = a.fanStallRpm
        let p = model.status.power
        batteryAutoProfile = p.batteryAutoProfileEnabled
        batteryProfile = p.batteryProfile
    }
}

struct SensorsView: View {
    @ObservedObject var model: ThermalCtlModel
    @State private var filterText: String = ""

    private var filteredSensors: [SensorReading] {
        let all = model.status.temperatures.sensors
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter {
            $0.id.lowercased().contains(q) || $0.label.lowercased().contains(q)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                SectionCard(title: "System and Hardware") {
                    VStack(spacing: 8) {
                        HStack {
                            Text("Machine Model")
                            Spacer()
                            Text(model.status.machineModel).foregroundStyle(.secondary)
                        }
                        Divider()
                        HStack {
                            Text("Detected Fans")
                            Spacer()
                            Text("\(model.status.fans.count)").foregroundStyle(.secondary)
                        }
                        if let fan = model.primaryFan {
                            Divider()
                            HStack {
                                Text("Primary Fan Range")
                                Spacer()
                                Text("\(fan.minRpm)–\(fan.maxRpm) RPM").foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                SectionCard(
                    title: "AppleSMC Temperature Sensors (\(filteredSensors.count))",
                    subtitle: "Live sensor readings updated while Sensors tab is active"
                ) {
                    TextField("Filter by SMC key or name", text: $filterText)
                        .textFieldStyle(.roundedBorder)

                    VStack(spacing: 6) {
                        ForEach(filteredSensors) { sensor in
                            HStack {
                                Text(sensor.id)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 48, alignment: .leading)
                                Text(sensor.label)
                                    .font(.callout)
                                Spacer()
                                TempBadge(temp: sensor.temp)
                            }
                            if sensor.id != filteredSensors.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
    }
}
