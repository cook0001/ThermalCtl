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

public final class ConfigStore {
    public static let systemConfigPath = "/Library/Application Support/ThermalCtl/config.json"

    public static func defaultConfigPath() -> String {
        if let env = ProcessInfo.processInfo.environment["THERMALCTL_CONFIG"], !env.isEmpty {
            return env
        }
        if geteuid() == 0 {
            return systemConfigPath
        }
        if FileManager.default.isReadableFile(atPath: systemConfigPath) {
            return systemConfigPath
        }
        let home = NSHomeDirectory()
        return "\(home)/Library/Application Support/ThermalCtl/config.json"
    }

    public let configPath: String
    public private(set) var config: ThermalConfig
    private let minRpm: Int
    private let maxRpm: Int

    public init(configPath: String? = nil, minRpm: Int = 790, maxRpm: Int = 1900) {
        self.configPath = configPath ?? Self.defaultConfigPath()
        self.minRpm = minRpm
        self.maxRpm = maxRpm
        self.config = ThermalConfig.defaults
        self.config = load()
    }

    public static func migrateRawJSON(
        _ data: Data,
        minRpm: Int = 790,
        maxRpm: Int = 1900
    ) -> (config: ThermalConfig, migrated: Bool) {
        var cfg = ThermalConfig.defaults
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (cfg, false)
        }

        var migrated = false
        let version = obj["version"] as? Int ?? 1

        if let profile = obj["active_profile"] as? String, FanProfile.validNames.contains(profile) {
            cfg.activeProfile = profile
        }
        if let source = obj["sensor_source"] as? String, !source.isEmpty {
            cfg.sensorSource = source
        }
        if let tuning = obj["tuning"] as? [String: Any] {
            if let db = tuning["hysteresis_deadband"] as? Double {
                cfg.tuning.hysteresisDeadband = clamp(db, min: 0.0, max: 20.0)
            }
            if let sr = tuning["step_down_rate"] as? Double {
                cfg.tuning.stepDownRate = sr
            } else if let srInt = tuning["step_down_rate"] as? Int {
                cfg.tuning.stepDownRate = Double(srInt)
            }
            if let sw = tuning["smoothing_window_sec"] as? Int {
                cfg.tuning.smoothingWindowSec = max(1, sw)
            }
        }
        if let alerts = obj["alerts"] as? [String: Any] {
            if let enabled = alerts["enabled"] as? Bool {
                cfg.alerts.enabled = enabled
            }
            if let crit = alerts["crit_temp_threshold"] as? Double {
                cfg.alerts.critTempThreshold = clamp(crit, min: 50.0, max: 110.0)
            } else if let critInt = alerts["crit_temp_threshold"] as? Int {
                cfg.alerts.critTempThreshold = clamp(Double(critInt), min: 50.0, max: 110.0)
            }
            if let stall = alerts["fan_stall_rpm"] as? Int {
                cfg.alerts.fanStallRpm = max(0, stall)
            }
        }
        if let power = obj["power"] as? [String: Any] {
            if let enabled = power["battery_auto_profile_enabled"] as? Bool {
                cfg.power.batteryAutoProfileEnabled = enabled
            }
            if let prof = power["battery_profile"] as? String, FanProfile.validNames.contains(prof) {
                cfg.power.batteryProfile = prof
            }
        }

        let span = max(1.0, Double(maxRpm - minRpm))
        if let rawCurve = obj["custom_curve"] as? [Any], !rawCurve.isEmpty {
            let looksLikeRpm = version < ThermalConfig.currentVersion && rawCurve.contains { item in
                if let pair = item as? [Any], pair.count >= 2, let num = pair[1] as? NSNumber {
                    return num.doubleValue > 100.0
                }
                if let dict = item as? [String: Any], let num = dict["rpm"] as? NSNumber {
                    return num.doubleValue > 100.0
                }
                return false
            }

            var pts: [[Double]] = []
            for item in rawCurve {
                var temp: Double?
                var val: Double?
                var isRpm = false
                if let pair = item as? [Any], pair.count >= 2,
                   let tNum = pair[0] as? NSNumber, let vNum = pair[1] as? NSNumber {
                    temp = tNum.doubleValue
                    val = vNum.doubleValue
                } else if let dict = item as? [String: Any], let tNum = dict["temp"] as? NSNumber {
                    temp = tNum.doubleValue
                    if let pNum = dict["percent"] as? NSNumber {
                        val = pNum.doubleValue
                    } else if let rNum = dict["rpm"] as? NSNumber {
                        val = rNum.doubleValue
                        isRpm = true
                    }
                }
                guard let t = temp, let v = val else { continue }
                let pct: Double
                if looksLikeRpm || isRpm || v > 100.0 {
                    pct = (clamp((v - Double(minRpm)) / span * 100.0, min: 0.0, max: 100.0) * 10.0).rounded() / 10.0
                    migrated = true
                } else {
                    pct = (clamp(v, min: 0.0, max: 100.0) * 10.0).rounded() / 10.0
                }
                pts.append([(clamp(t, min: 0.0, max: 110.0) * 10.0).rounded() / 10.0, pct])
            }
            if pts.count >= 2 {
                pts.sort { $0[0] < $1[0] }
                cfg.customCurve = pts
            }
        }

        if version < ThermalConfig.currentVersion {
            if cfg.tuning.stepDownRate > 25.0 {
                cfg.tuning.stepDownRate = (clamp((cfg.tuning.stepDownRate / span) * 100.0, min: 0.5, max: 25.0) * 10.0).rounded() / 10.0
                migrated = true
            }
            cfg.version = ThermalConfig.currentVersion
            migrated = true
        }

        cfg.tuning.stepDownRate = clamp(cfg.tuning.stepDownRate, min: 0.1, max: 100.0)
        return (cfg, migrated)
    }

    public func load() -> ThermalConfig {
        guard FileManager.default.fileExists(atPath: configPath),
              let data = FileManager.default.contents(atPath: configPath) else {
            return ThermalConfig.defaults
        }
        let (migratedCfg, didMigrate) = Self.migrateRawJSON(data, minRpm: minRpm, maxRpm: maxRpm)
        config = migratedCfg
        if didMigrate {
            let dir = (configPath as NSString).deletingLastPathComponent
            if FileManager.default.isWritableFile(atPath: dir) {
                _ = save(migratedCfg)
            }
        }
        return migratedCfg
    }

    @discardableResult
    public func save(_ newConfig: ThermalConfig? = nil) -> Bool {
        if let newConfig {
            config = newConfig
        }
        config.version = ThermalConfig.currentVersion
        do {
            let url = URL(fileURLWithPath: configPath)
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            var encoded = try encoder.encode(config)
            encoded.append(0x0A)

            let tmpPath = "\(configPath).tmp.\(getpid())"
            let tmpURL = URL(fileURLWithPath: tmpPath)
            try encoded.write(to: tmpURL, options: .atomic)
            chmod(tmpPath, 0o644)
            if rename(tmpPath, configPath) != 0 {
                try? FileManager.default.removeItem(atPath: tmpPath)
                return false
            }
            return true
        } catch {
            return false
        }
    }
}
