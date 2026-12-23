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

import Foundation

public enum FanProfile {
    public static let validNames: [String] = [
        "firmware",
        "quiet",
        "balanced",
        "performance",
        "maximum",
        "custom",
    ]

    public static let defaultProfiles: [String: [CurvePoint]] = [
        "quiet": [
            CurvePoint(temp: 40.0, percent: 0.0),
            CurvePoint(temp: 58.0, percent: 5.0),
            CurvePoint(temp: 68.0, percent: 28.0),
            CurvePoint(temp: 78.0, percent: 64.0),
            CurvePoint(temp: 85.0, percent: 100.0),
        ],
        "balanced": [
            CurvePoint(temp: 40.0, percent: 5.0),
            CurvePoint(temp: 55.0, percent: 19.0),
            CurvePoint(temp: 65.0, percent: 42.0),
            CurvePoint(temp: 75.0, percent: 73.0),
            CurvePoint(temp: 82.0, percent: 100.0),
        ],
        "performance": [
            CurvePoint(temp: 35.0, percent: 28.0),
            CurvePoint(temp: 50.0, percent: 50.0),
            CurvePoint(temp: 62.0, percent: 73.0),
            CurvePoint(temp: 72.0, percent: 95.0),
            CurvePoint(temp: 80.0, percent: 100.0),
        ],
        "maximum": [
            CurvePoint(temp: 0.0, percent: 100.0),
            CurvePoint(temp: 100.0, percent: 100.0),
        ],
    ]
}

public func clamp(_ value: Double, min lo: Double, max hi: Double) -> Double {
    return Swift.max(lo, Swift.min(hi, value))
}

public func percentToRpm(_ percent: Double, minRpm: Int, maxRpm: Int) -> Int {
    let pct = clamp(percent, min: 0.0, max: 100.0)
    guard maxRpm > minRpm else { return minRpm }
    return Int((Double(minRpm) + (pct / 100.0) * Double(maxRpm - minRpm)).rounded())
}

public func rpmToPercent(_ rpm: Double, minRpm: Int, maxRpm: Int) -> Double {
    guard maxRpm > minRpm else { return 0.0 }
    return clamp(((rpm - Double(minRpm)) / Double(maxRpm - minRpm)) * 100.0, min: 0.0, max: 100.0)
}

public func interpolateCurve(temp: Double, points: [CurvePoint]) -> Double {
    guard let first = points.first, let last = points.last else {
        return 0.0
    }
    if temp <= first.temp {
        return clamp(first.percent, min: 0.0, max: 100.0)
    }
    if temp >= last.temp {
        return clamp(last.percent, min: 0.0, max: 100.0)
    }
    for i in 0..<(points.count - 1) {
        let p1 = points[i]
        let p2 = points[i + 1]
        if p1.temp <= temp && temp <= p2.temp {
            if p2.temp == p1.temp {
                return clamp(p2.percent, min: 0.0, max: 100.0)
            }
            let factor = (temp - p1.temp) / (p2.temp - p1.temp)
            return clamp(p1.percent + factor * (p2.percent - p1.percent), min: 0.0, max: 100.0)
        }
    }
    return clamp(last.percent, min: 0.0, max: 100.0)
}

public final class CurveEngine {
    public private(set) var activeProfile: String = "balanced"
    public private(set) var customPoints: [CurvePoint] = FanProfile.defaultProfiles["balanced"] ?? []
    public var hysteresisDeadband: Double
    public var stepDownRate: Double
    public var smoothingWindowSec: Int
    public var criticalTempThreshold: Double

    public private(set) var lastTargetPct: Double?
    public private(set) var lastPeakTemp: Double?
    public private(set) var lastEvalTime: Double?
    public private(set) var emergencyActive: Bool = false

    private var tempHistory: [(time: Double, temp: Double)] = []

    public init(
        customPoints: [CurvePoint]? = nil,
        hysteresisDeadband: Double = 2.0,
        stepDownRate: Double = 3.0,
        smoothingWindowSec: Int = 2,
        criticalTemp: Double = 84.0
    ) {
        self.hysteresisDeadband = clamp(hysteresisDeadband, min: 0.0, max: 20.0)
        self.stepDownRate = clamp(stepDownRate, min: 0.1, max: 100.0)
        self.smoothingWindowSec = max(1, smoothingWindowSec)
        self.criticalTempThreshold = clamp(criticalTemp, min: 50.0, max: 110.0)
        if let customPoints, customPoints.count >= 2 {
            _ = setCustomPoints(customPoints, activate: false)
        }
    }

    public func resetState() {
        lastTargetPct = nil
        lastPeakTemp = nil
        lastEvalTime = nil
        emergencyActive = false
    }

    public func resetForWake() {
        resetState()
        tempHistory.removeAll()
    }

    @discardableResult
    public func setProfile(_ name: String) -> Bool {
        guard FanProfile.validNames.contains(name) else { return false }
        activeProfile = name
        resetState()
        return true
    }

    @discardableResult
    public func setCustomPoints(_ points: [CurvePoint], activate: Bool = true) -> Bool {
        let normalized = points.map {
            CurvePoint(
                temp: (clamp($0.temp, min: 0.0, max: 110.0) * 10.0).rounded() / 10.0,
                percent: (clamp($0.percent, min: 0.0, max: 100.0) * 10.0).rounded() / 10.0
            )
        }.sorted { $0.temp < $1.temp }

        guard normalized.count >= 2 else { return false }
        customPoints = normalized
        if activate {
            activeProfile = "custom"
            resetState()
        }
        return true
    }

    public func updateTuning(_ tuning: TuningConfig) {
        hysteresisDeadband = clamp(tuning.hysteresisDeadband, min: 0.0, max: 20.0)
        stepDownRate = clamp(tuning.stepDownRate, min: 0.1, max: 100.0)
        smoothingWindowSec = max(1, tuning.smoothingWindowSec)
        if let crit = tuning.criticalTemp {
            criticalTempThreshold = clamp(crit, min: 50.0, max: 110.0)
        }
    }

    public func curvePoints(for profileName: String) -> [CurvePoint] {
        if profileName == "custom" {
            return customPoints
        }
        if profileName == "firmware" {
            return []
        }
        return FanProfile.defaultProfiles[profileName] ?? FanProfile.defaultProfiles["balanced"] ?? []
    }

    private func recordTemp(_ currentTemp: Double, now: Double) -> Double {
        tempHistory.append((now, currentTemp))
        let cutoff = now - Double(smoothingWindowSec)
        while tempHistory.count > 1, let first = tempHistory.first, first.time < cutoff {
            tempHistory.removeFirst()
        }
        let sum = tempHistory.reduce(0.0) { $0 + $1.temp }
        return sum / Double(tempHistory.count)
    }

    /// Mirrors Python FanCurveManager.evaluate() exactly for shared test vector parity.
    public func evaluate(currentTemp: Double, now: Double = ProcessInfo.processInfo.systemUptime) -> Double? {
        let avgTemp = recordTemp(currentTemp, now: now)

        if currentTemp >= criticalTempThreshold {
            emergencyActive = true
            lastTargetPct = 100.0
            lastPeakTemp = currentTemp
            lastEvalTime = now
            return 100.0
        }

        emergencyActive = false

        if activeProfile == "firmware" {
            lastTargetPct = nil
            lastPeakTemp = nil
            lastEvalTime = now
            return nil
        }

        let effectiveTemp: Double
        if let peak = lastPeakTemp, currentTemp > peak {
            effectiveTemp = max(currentTemp, avgTemp)
        } else {
            effectiveTemp = avgTemp
        }

        let points = curvePoints(for: activeProfile)
        let rawPct = interpolateCurve(temp: effectiveTemp, points: points)
        let dt = lastEvalTime.map { max(0.0, now - $0) } ?? 1.0

        let targetPct: Double
        if let prevTarget = lastTargetPct, let prevPeak = lastPeakTemp {
            if rawPct < prevTarget {
                if effectiveTemp > (prevPeak - hysteresisDeadband) {
                    targetPct = prevTarget
                } else {
                    let maxDrop = stepDownRate * dt
                    let stepped = max(rawPct, prevTarget - maxDrop)
                    targetPct = stepped
                    if stepped <= rawPct {
                        lastPeakTemp = effectiveTemp
                    }
                }
            } else {
                targetPct = rawPct
                if rawPct > prevTarget {
                    lastPeakTemp = effectiveTemp
                } else {
                    lastPeakTemp = max(prevPeak, effectiveTemp)
                }
            }
        } else {
            targetPct = rawPct
            lastPeakTemp = effectiveTemp
        }

        let rounded = (clamp(targetPct, min: 0.0, max: 100.0) * 100.0).rounded() / 100.0
        lastTargetPct = rounded
        lastEvalTime = now
        return rounded
    }

    public func previewPercent(temp: Double, profileName: String? = nil) -> Double {
        let name = profileName ?? activeProfile
        if name == "firmware" {
            return 0.0
        }
        return interpolateCurve(temp: temp, points: curvePoints(for: name))
    }

    public func snapshot() -> CurveSnapshot {
        CurveSnapshot(
            activeProfile: activeProfile,
            tuning: TuningConfig(
                hysteresisDeadband: hysteresisDeadband,
                stepDownRate: stepDownRate,
                smoothingWindowSec: smoothingWindowSec,
                criticalTemp: criticalTempThreshold
            ),
            profiles: FanProfile.defaultProfiles,
            customPoints: customPoints
        )
    }
}
