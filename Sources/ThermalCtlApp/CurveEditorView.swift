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

struct CurveEditorView: View {
    @ObservedObject var model: ThermalCtlModel
    @State private var editablePoints: [CurvePoint] = []
    @State private var loadedSignature: String = ""

    private var canMutate: Bool {
        model.status.daemonConnected && model.status.authorized
    }

    private var activeProfile: String {
        model.status.curve.activeProfile
    }

    private var activePoints: [CurvePoint] {
        if activeProfile == "firmware" { return [] }
        if activeProfile == "custom" { return model.status.curve.customPoints }
        return model.status.curve.profiles[activeProfile] ?? FanProfile.defaultProfiles["balanced"] ?? []
    }

    private var minRpm: Int { model.primaryFan?.minRpm ?? 790 }
    private var maxRpm: Int { model.primaryFan?.maxRpm ?? 1900 }

    private var plotPoints: [CurvePoint] {
        let sorted = activePoints.sorted { $0.temp < $1.temp }
        guard let first = sorted.first, let last = sorted.last else { return [] }
        var extended: [CurvePoint] = []
        if first.temp > 0 { extended.append(CurvePoint(temp: 0, percent: first.percent)) }
        extended.append(contentsOf: sorted)
        if last.temp < 100 { extended.append(CurvePoint(temp: 100, percent: last.percent)) }
        return extended
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                StatusBanner(model: model)

                SectionCard(
                    title: "Active Fan Curve",
                    subtitle: "Temperature (°C) versus normalized fan effort (%) with live operating point"
                ) {
                    if activeProfile == "firmware" {
                        Text("Hardware SMC firmware controls fan speed automatically. Emergency thermal override remains active.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 200, alignment: .center)
                    } else {
                        curveChart
                            .frame(height: 220)
                    }

                    HStack(spacing: 8) {
                        ForEach(FanProfile.validNames, id: \.self) { name in
                            Button(name == "firmware" ? "Firmware" : name.capitalized) {
                                model.setProfile(name)
                            }
                            .buttonStyle(.bordered)
                            .tint(activeProfile == name ? .accentColor : nil)
                            .disabled(!canMutate)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }

                if !activePoints.isEmpty {
                    SectionCard(title: "Active Profile Points", subtitle: "Mapped to primary fan range (\(minRpm)–\(maxRpm) RPM)") {
                        VStack(spacing: 8) {
                            ForEach(Array(activePoints.enumerated()), id: \.offset) { idx, pt in
                                HStack {
                                    Text(String(format: "%.1f °C", pt.temp))
                                        .font(.body.monospacedDigit())
                                    Spacer()
                                    Text(
                                        String(
                                            format: "%.0f%% (%d RPM)",
                                            pt.percent,
                                            percentToRpm(pt.percent, minRpm: minRpm, maxRpm: maxRpm)
                                        )
                                    )
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                }
                                if idx < activePoints.count - 1 {
                                    Divider()
                                }
                            }
                        }
                    }
                }

                SectionCard(title: "Custom Curve Editor", subtitle: "Edit temperature and effort thresholds and apply to the daemon") {
                    VStack(spacing: 10) {
                        ForEach(editablePoints.indices, id: \.self) { idx in
                            HStack(spacing: 12) {
                                Text("Point \(idx + 1)")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 56, alignment: .leading)

                                Stepper(
                                    value: $editablePoints[idx].temp,
                                    in: 20...100,
                                    step: 1
                                ) {
                                    Text(String(format: "%.0f °C", editablePoints[idx].temp))
                                        .font(.callout.monospacedDigit())
                                        .frame(width: 54, alignment: .trailing)
                                }

                                Stepper(
                                    value: $editablePoints[idx].percent,
                                    in: 0...100,
                                    step: 5
                                ) {
                                    Text(String(format: "%.0f%%", editablePoints[idx].percent))
                                        .font(.callout.monospacedDigit())
                                        .frame(width: 44, alignment: .trailing)
                                }

                                Text("\(percentToRpm(editablePoints[idx].percent, minRpm: minRpm, maxRpm: maxRpm)) RPM")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 72, alignment: .trailing)

                                Button(role: .destructive) {
                                    if editablePoints.count > 2 {
                                        editablePoints.remove(at: idx)
                                    }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .disabled(editablePoints.count <= 2)
                            }
                            if idx < editablePoints.count - 1 {
                                Divider()
                            }
                        }

                        HStack(spacing: 10) {
                            Button("Add Point") {
                                editablePoints.append(nextSuggestedPoint(from: editablePoints))
                            }
                            Button("Save Custom Curve") {
                                model.setCustomCurve(editablePoints)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!canMutate || editablePoints.count < 2)

                            Button("Reset to Balanced") {
                                editablePoints = FanProfile.defaultProfiles["balanced"] ?? []
                                model.setCustomCurve(editablePoints)
                            }
                            .disabled(!canMutate)
                        }
                        .padding(.top, 6)
                    }
                }
            }
            .padding(20)
        }
        .onAppear(perform: syncEditablePoints)
        .onChange(of: model.status.curve.customPoints) { _ in
            syncEditablePoints()
        }
    }

    private var curveChart: some View {
        let liveTemp = model.status.temperatures.controlTemp
        let livePct = model.primaryFan?.percent

        return Chart {
            ForEach(Array(plotPoints.enumerated()), id: \.offset) { _, pt in
                AreaMark(
                    x: .value("Temp", pt.temp),
                    y: .value("Effort", pt.percent)
                )
                .foregroundStyle(Color.accentColor.opacity(0.14))

                LineMark(
                    x: .value("Temp", pt.temp),
                    y: .value("Effort", pt.percent)
                )
                .foregroundStyle(Color.accentColor)
                .lineStyle(StrokeStyle(lineWidth: 2))
            }

            ForEach(Array(activePoints.enumerated()), id: \.offset) { _, pt in
                PointMark(
                    x: .value("Temp", pt.temp),
                    y: .value("Effort", pt.percent)
                )
                .foregroundStyle(Color.accentColor)
                .symbolSize(40)
            }

            if let pct = livePct, liveTemp > 0 {
                PointMark(
                    x: .value("Temp", liveTemp),
                    y: .value("Effort", pct)
                )
                .foregroundStyle(Color.orange)
                .symbolSize(70)
            }
        }
        .chartXScale(domain: 0...100)
        .chartYScale(domain: 0...100)
        .chartXAxisLabel("Temperature (°C)")
        .chartYAxisLabel("Fan Effort (%)")
    }

    private func syncEditablePoints() {
        let pts = model.status.curve.customPoints
        let sig = pts.map { "\($0.temp):\($0.percent)" }.joined(separator: ",")
        if sig != loadedSignature && !pts.isEmpty {
            loadedSignature = sig
            editablePoints = pts
        }
    }

    private func nextSuggestedPoint(from points: [CurvePoint]) -> CurvePoint {
        let sorted = points.sorted { $0.temp < $1.temp }
        guard let last = sorted.last else {
            return CurvePoint(temp: 50, percent: 30)
        }
        if last.temp <= 92.0 {
            return CurvePoint(temp: (last.temp + 8.0).rounded(), percent: min(100.0, last.percent + 15.0))
        }
        if last.temp < 100.0 {
            return CurvePoint(temp: min(100.0, (last.temp + 2.0).rounded()), percent: min(100.0, last.percent + 10.0))
        }
        var bestIdx = 0
        var bestGap = -1.0
        for i in 0..<max(0, sorted.count - 1) {
            let gap = sorted[i + 1].temp - sorted[i].temp
            if gap > bestGap {
                bestGap = gap
                bestIdx = i
            }
        }
        if sorted.count >= 2 && bestGap >= 2.0 {
            let p1 = sorted[bestIdx]
            let p2 = sorted[bestIdx + 1]
            let midTemp = ((p1.temp + p2.temp) / 2.0).rounded()
            let midPct = (((p1.percent + p2.percent) / 2.0) / 5.0).rounded() * 5.0
            return CurvePoint(temp: midTemp, percent: clamp(midPct, min: 0.0, max: 100.0))
        }
        return CurvePoint(temp: 95.0, percent: min(100.0, last.percent))
    }
}
