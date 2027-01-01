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

import ThermalCtlCore
import SwiftUI

struct SectionCard<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

struct TempBadge: View {
    let temp: Double

    private var tint: Color {
        if temp >= 78.0 { return .red }
        if temp >= 65.0 { return .orange }
        return .primary
    }

    var body: some View {
        Text(temp > 0 ? String(format: "%.1f °C", temp) : "-- °C")
            .font(.system(.callout, design: .monospaced).weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(temp >= 65.0 ? 0.14 : 0.08))
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct StatusBanner: View {
    @ObservedObject var model: ThermalCtlModel

    private enum BannerKind {
        case error(String)
        case criticalAlert(String)
        case updateError(String)
        case updateAvailable(UpdateRelease)
        case info(String)

        var isCritical: Bool {
            switch self {
            case .error, .criticalAlert, .updateError: return true
            case .updateAvailable, .info: return false
            }
        }

        var message: String {
            switch self {
            case .error(let msg), .criticalAlert(let msg), .updateError(let msg), .info(let msg):
                return msg
            case .updateAvailable(let rel):
                return "ThermalCtl v\(rel.version) is available."
            }
        }
    }

    private var bannerKind: BannerKind? {
        if let err = model.errorMessage {
            return .error(err)
        }
        if model.status.alerts.enabled, let alert = model.status.activeAlerts.first {
            return .criticalAlert("\(alert.title): \(alert.message)")
        }
        if let uerr = model.updateError {
            return .updateError(uerr)
        }
        if let release = model.availableUpdate, !model.updateBannerDismissed {
            return .updateAvailable(release)
        }
        if !model.status.conflicts.isEmpty {
            return .info("Conflicting fan utility active: \(model.status.conflicts.joined(separator: ", "))")
        }
        if !model.status.daemonConnected {
            return .info("Daemon not running (read-only SMC mode). Install thermalctld via sudo ./scripts/install-daemon.sh to enable fan control.")
        }
        if !model.status.authorized {
            return .info("Connected read-only: your account is not authorized to change fan speeds.")
        }
        return nil
    }

    var body: some View {
        if let kind = bannerKind {
            HStack(spacing: 10) {
                Image(systemName: kind.isCritical ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .foregroundStyle(kind.isCritical ? Color.red : Color.accentColor)
                Text(kind.message)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                switch kind {
                case .error:
                    Button("Dismiss") {
                        model.errorMessage = nil
                    }
                    .buttonStyle(.borderless)
                case .updateError:
                    Button("Open Release Page") {
                        model.openReleasePage()
                    }
                    .buttonStyle(.borderless)
                    Button("Dismiss") {
                        model.updateError = nil
                    }
                    .buttonStyle(.borderless)
                case .updateAvailable(let release):
                    if model.isDownloadingUpdate {
                        ProgressView()
                            .controlSize(.small)
                        Text("Verifying...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        if release.pkgDownloadURL != nil {
                            Button("Install Update") {
                                model.downloadAndInstallUpdate()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        Button("Release Notes") {
                            model.openReleasePage()
                        }
                        .buttonStyle(.borderless)
                        Button("Skip") {
                            model.skipAvailableUpdate()
                        }
                        .buttonStyle(.borderless)
                        Button("Later") {
                            model.dismissUpdateBanner()
                        }
                        .buttonStyle(.borderless)
                    }
                case .criticalAlert, .info:
                    EmptyView()
                }
            }
            .padding(12)
            .background((kind.isCritical ? Color.red : Color.accentColor).opacity(0.10))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke((kind.isCritical ? Color.red : Color.accentColor).opacity(0.28), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}

struct DashboardView: View {
    @ObservedObject var model: ThermalCtlModel
    @State private var manualSliderPct: Double = 35.0
    @State private var selectedManualFan: String = "all"

    private let profiles: [(key: String, title: String, subtitle: String)] = [
        ("firmware", "Firmware Auto", "Apple SMC manages fan speed automatically"),
        ("quiet", "Quiet", "Low acoustic profile for light desktop use"),
        ("balanced", "Balanced", "Default curve balancing acoustics and cooling"),
        ("performance", "Performance", "Steeper curve for sustained CPU or GPU loads"),
        ("maximum", "Maximum (100%)", "Runs fans at maximum rated RPM"),
        ("custom", "Custom Curve", "User-defined temperature-to-effort thresholds"),
    ]

    private var canMutate: Bool {
        model.status.daemonConnected && model.status.authorized
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                StatusBanner(model: model)
                heroFanCard

                if model.status.fans.count > 1 {
                    multiFanCard
                }

                thermalSensorsCard
                profilesCard
                manualOverrideCard
            }
            .padding(20)
        }
        .onAppear {
            syncManualSlider(fallbackToCurrentPercent: true)
        }
        .onChange(of: model.status.manualOverrides) { _ in
            syncManualSlider(fallbackToCurrentPercent: false)
        }
        .onChange(of: selectedManualFan) { _ in
            syncManualSlider(fallbackToCurrentPercent: true)
        }
    }

    private func syncManualSlider(fallbackToCurrentPercent: Bool) {
        let overrides = model.status.manualOverrides
        if selectedManualFan != "all", let fanOverride = overrides[selectedManualFan] {
            manualSliderPct = fanOverride
            return
        }
        if let primaryId = model.primaryFan?.id, let primaryOverride = overrides[primaryId] {
            manualSliderPct = primaryOverride
            return
        }
        if let anyOverride = overrides.values.first {
            manualSliderPct = anyOverride
            return
        }
        if fallbackToCurrentPercent {
            let targetFan = (selectedManualFan == "all")
                ? model.primaryFan
                : model.status.fans.first(where: { $0.id == selectedManualFan })
            if let pct = targetFan?.percent {
                manualSliderPct = pct.rounded()
            }
        }
    }

    private var heroFanCard: some View {
        let fan = model.primaryFan
        let minRpm = fan?.minRpm ?? 790
        let maxRpm = fan?.maxRpm ?? 1900
        let pct = fan?.percent ?? 0.0

        return SectionCard(title: fan?.label ?? "Cooling Fan") {
            VStack(spacing: 12) {
                HStack {
                    Text(model.status.machineModel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    let powerTag = model.status.powerSource == "battery" ? "Battery" : "AC"
                    let statusText = model.status.daemonConnected
                        ? "Daemon Active (\(model.status.mode.capitalized) · \(powerTag))"
                        : "Read-Only"
                    Text(statusText)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (model.status.daemonConnected ? Color.accentColor : Color.secondary)
                                .opacity(0.14)
                        )
                        .foregroundStyle(model.status.daemonConnected ? Color.accentColor : Color.secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(fan?.currentRpm.map(String.init) ?? "--")
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                    Text("RPM")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                Text(targetSummary)
                    .font(.callout)
                    .foregroundStyle(.secondary)

                ProgressView(value: clamp(pct / 100.0, min: 0.0, max: 1.0))
                    .progressViewStyle(.linear)

                HStack {
                    Text("Min: \(minRpm) RPM")
                    Spacer()
                    Text("Driver: \(fan?.driver ?? "applesmc")")
                    Spacer()
                    Text("Max: \(maxRpm) RPM")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var targetSummary: String {
        switch model.status.mode {
        case "firmware":
            return "Hardware SMC firmware controls speed"
        case "manual":
            if let pct = model.status.manualOverrides.values.first, let fan = model.primaryFan {
                let rpm = percentToRpm(pct, minRpm: fan.minRpm, maxRpm: fan.maxRpm)
                return String(format: "Manual lock: %.0f%% (%d RPM)", pct, rpm)
            }
            return "Manual override active"
        case "emergency":
            return "Emergency thermal override: 100%"
        default:
            if let pct = model.status.calculatedTargetPct, let rpm = model.status.calculatedTargetRpm {
                return String(format: "Curve target: %d RPM (%.0f%%)", rpm, pct)
            }
            return "Monitoring"
        }
    }

    private var multiFanCard: some View {
        SectionCard(title: "All Cooling Fans") {
            VStack(spacing: 10) {
                ForEach(model.status.fans) { fan in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fan.label).font(.body.weight(.medium))
                            Text("\(fan.minRpm)–\(fan.maxRpm) RPM · \(fan.manualMode ? "Manual" : "Firmware")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text("\(fan.currentRpm.map(String.init) ?? "--") RPM (\(Int(fan.percent.rounded()))%)")
                                .font(.callout.monospacedDigit().weight(.medium))
                            ProgressView(value: clamp(fan.percent / 100.0, min: 0.0, max: 1.0))
                                .frame(width: 120)
                        }
                    }
                    if fan.id != model.status.fans.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    private var thermalSensorsCard: some View {
        let temps = model.status.temperatures
        let sourceBinding = Binding<String>(
            get: { model.status.sensorSource },
            set: { model.setSensorSource($0) }
        )

        return SectionCard(title: "Thermal Sensors", subtitle: "Sensor input driving the active curve") {
            VStack(spacing: 10) {
                HStack {
                    Text("Control Source")
                    Spacer()
                    Picker("Control Source", selection: sourceBinding) {
                        ForEach(model.status.sensorSources) { src in
                            Text(src.name).tag(src.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                    .disabled(!canMutate)
                }

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("CPU")
                        Text(temps.cpuLabel).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    TempBadge(temp: temps.cpuTemp)
                }

                ForEach(temps.gpuTemps) { gpu in
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(gpu.name)
                            Text("AppleSMC diode sensor").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        TempBadge(temp: gpu.temp)
                    }
                }

                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Active Control Input").fontWeight(.medium)
                        Text("Effective temperature used by curve engine").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    TempBadge(temp: temps.controlTemp)
                }
            }
        }
    }

    private var profilesCard: some View {
        let active = model.status.curve.activeProfile
        let isManual = !model.status.manualOverrides.isEmpty

        return SectionCard(title: "Cooling Profiles") {
            VStack(spacing: 6) {
                ForEach(profiles, id: \.key) { item in
                    let isSelected = (item.key == active) && !isManual
                    Button {
                        model.setProfile(item.key)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.body.weight(isSelected ? .semibold : .regular))
                                Text(item.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 10)
                        .background(isSelected ? Color.accentColor.opacity(0.10) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canMutate)
                }
            }
        }
    }

    private var manualOverrideCard: some View {
        let isManual = !model.status.manualOverrides.isEmpty
        let manualToggle = Binding<Bool>(
            get: { isManual },
            set: { enabled in
                if enabled {
                    model.setManualPercent(fanId: selectedManualFan, percent: manualSliderPct)
                } else {
                    model.setProfile(model.status.curve.activeProfile)
                }
            }
        )
        let fan = (selectedManualFan == "all")
            ? model.primaryFan
            : (model.status.fans.first(where: { $0.id == selectedManualFan }) ?? model.primaryFan)
        let equivRpm = percentToRpm(manualSliderPct, minRpm: fan?.minRpm ?? 790, maxRpm: fan?.maxRpm ?? 1900)

        return SectionCard(title: "Manual Speed Override", subtitle: "Lock fans to a fixed effort percentage") {
            VStack(spacing: 12) {
                Toggle("Lock Fan Speed", isOn: manualToggle)
                    .disabled(!canMutate)

                if model.status.fans.count > 1 {
                    HStack {
                        Text("Target Fan")
                        Spacer()
                        Picker("Target Fan", selection: $selectedManualFan) {
                            Text("All Fans").tag("all")
                            ForEach(model.status.fans) { f in
                                Text(f.label).tag(f.id)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 200)
                        .disabled(!canMutate)
                    }
                }

                HStack(spacing: 12) {
                    Slider(value: $manualSliderPct, in: 0...100, step: 1) { editing in
                        if !editing && isManual {
                            model.setManualPercent(fanId: selectedManualFan, percent: manualSliderPct)
                        }
                    }
                    .disabled(!canMutate || !isManual)

                    Text("\(Int(manualSliderPct.rounded()))% (\(equivRpm) RPM)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 120, alignment: .trailing)
                }
            }
        }
    }
}
