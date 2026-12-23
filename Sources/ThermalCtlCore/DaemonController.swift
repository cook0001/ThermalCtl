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

import CSMC
import Darwin
import Foundation

private func daemonPowerCallback(_ event: CSMCPowerEvent_t, _ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let controller = Unmanaged<DaemonController>.fromOpaque(context).takeUnretainedValue()
    switch event {
    case CSMC_POWER_WILL_SLEEP:
        controller.handleSystemWillSleep()
    case CSMC_POWER_DID_WAKE:
        controller.handleSystemDidWake(isDarkWake: csmc_is_dark_wake() == 1)
    case CSMC_POWER_DISPLAY_WAKE:
        controller.handleDisplayDidWake()
    case CSMC_POWER_SOURCE_CHANGED:
        let onBattery = (csmc_is_on_battery() == 1)
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        controller.handlePowerSourceChanged(onBattery: onBattery, lowPowerMode: lowPower)
    default:
        break
    }
}

public final class DaemonController {
    private static let readOnlyActions: Set<String> = ["status", "summary", "get_history"]
    private static let maxRequestBytes = 65536
    private static let stallConfirmSamples = 3

    public let hardware: HardwareBackend
    public let configStore: ConfigStore
    public let curveEngine: CurveEngine
    public let socketPath: String

    private var sensorSource: String
    private var manualOverride: [String: Double] = [:]
    private var alertsConfig: AlertsConfig
    private var powerConfig: PowerConfig
    private var acProfile: String
    private var powerSource: String
    private var lowPowerMode: Bool
    private var sleepState: String = "awake"
    private var sessionBatteryProfileOverridden = false
    private var activeAlerts: [AlertItem] = []
    private var history: [HistorySample] = []
    private var lastFanTargetsRpm: [String: Int] = [:]
    private var consecutiveStallSamples: [String: Int] = [:]
    private var lastCritLogTime: Double = 0
    private var lastStallLogTime: Double = 0

    private var cachedTemps: TemperatureReport?
    private var previousControlTemp: Double?
    private var cachedAllSensorsTemps: TemperatureReport?
    private var cachedAllSensorsAt: Double = 0
    private var cachedFans: [FanStatus] = []
    private var lastFullStatusClientAt: Double = 0
    private var needsImmediateControlStep = false

    private let lock = NSLock()
    private let encoder = JSONEncoder()
    private var serverFD: Int32 = -1
    private var wakeReadFD: Int32 = -1
    private var wakeWriteFD: Int32 = -1
    private var powerMonitorHandle: UnsafeMutableRawPointer?
    private var lowPowerObserver: NSObjectProtocol?
    private var running = false
    private let daemonUID = geteuid()

    public init(
        socketPath: String? = nil,
        configPath: String? = nil,
        hardware: HardwareBackend? = nil,
        initialPowerSource: String? = nil,
        initialLowPowerMode: Bool? = nil
    ) {
        let hw = hardware ?? AppleSMCBackend()
        self.hardware = hw
        let primary = hw.fanDescriptors.first
        self.configStore = ConfigStore(
            configPath: configPath,
            minRpm: primary?.minRpm ?? 790,
            maxRpm: primary?.maxRpm ?? 1900
        )

        let cfg = configStore.config
        let customPts = cfg.customCurve.compactMap {
            $0.count >= 2 ? CurvePoint(temp: $0[0], percent: $0[1]) : nil
        }
        self.curveEngine = CurveEngine(
            customPoints: customPts,
            hysteresisDeadband: cfg.tuning.hysteresisDeadband,
            stepDownRate: cfg.tuning.stepDownRate,
            smoothingWindowSec: cfg.tuning.smoothingWindowSec,
            criticalTemp: cfg.alerts.critTempThreshold
        )
        if !curveEngine.setProfile(cfg.activeProfile) {
            curveEngine.setProfile("balanced")
        }

        self.sensorSource = cfg.sensorSource
        self.alertsConfig = cfg.alerts
        self.powerConfig = cfg.power
        self.acProfile = curveEngine.activeProfile
        self.powerSource = initialPowerSource ?? ((csmc_is_on_battery() == 1) ? "battery" : "ac")
        self.lowPowerMode = initialLowPowerMode ?? ProcessInfo.processInfo.isLowPowerModeEnabled
        self.socketPath = socketPath ?? SocketPaths.defaultDaemonSocketPath()

        if powerConfig.batteryAutoProfileEnabled && powerSource == "battery" {
            _ = curveEngine.setProfile(powerConfig.batteryProfile)
        }
    }

    private var autoProfileActiveLocked: Bool {
        powerConfig.batteryAutoProfileEnabled
            && powerSource == "battery"
            && !sessionBatteryProfileOverridden
            && manualOverride.isEmpty
    }

    private func currentModeLocked() -> String {
        if curveEngine.emergencyActive { return "emergency" }
        if !manualOverride.isEmpty { return "manual" }
        if curveEngine.activeProfile == "firmware" { return "firmware" }
        return "curve"
    }

    private func wakeLoop() {
        let fd = wakeWriteFD
        if fd >= 0 {
            var byte: UInt8 = 1
            _ = Darwin.write(fd, &byte, 1)
        }
    }

    public func handleSystemWillSleep() {
        lock.lock()
        sleepState = "sleeping"
        consecutiveStallSamples.removeAll()
        hardware.restoreFailsafe()
        hardware.invalidateWriteCache()
        lock.unlock()
        wakeLoop()
    }

    public func handleSystemDidWake(
        isDarkWake: Bool,
        onBattery: Bool? = nil,
        lowPowerMode: Bool? = nil
    ) {
        lock.lock()
        consecutiveStallSamples.removeAll()
        hardware.reconnectIfNeeded()
        hardware.invalidateWriteCache()
        curveEngine.resetForWake()
        powerSource = (onBattery ?? (csmc_is_on_battery() == 1)) ? "battery" : "ac"
        self.lowPowerMode = lowPowerMode ?? ProcessInfo.processInfo.isLowPowerModeEnabled
        if powerConfig.batteryAutoProfileEnabled && manualOverride.isEmpty && !sessionBatteryProfileOverridden {
            _ = curveEngine.setProfile(powerSource == "battery" ? powerConfig.batteryProfile : acProfile)
        }
        sleepState = isDarkWake ? "dark_wake" : "awake"
        if isDarkWake {
            hardware.restoreFailsafe()
        }
        needsImmediateControlStep = true
        lock.unlock()
        wakeLoop()
    }

    public func handleDisplayDidWake() {
        lock.lock()
        if sleepState == "dark_wake" {
            sleepState = "awake"
            hardware.invalidateWriteCache()
            curveEngine.resetForWake()
            needsImmediateControlStep = true
        }
        lock.unlock()
        wakeLoop()
    }

    public func handlePowerSourceChanged(onBattery: Bool, lowPowerMode: Bool) {
        lock.lock()
        let nextSource = onBattery ? "battery" : "ac"
        self.lowPowerMode = lowPowerMode
        if nextSource != powerSource {
            powerSource = nextSource
            sessionBatteryProfileOverridden = false
            if powerConfig.batteryAutoProfileEnabled && manualOverride.isEmpty {
                let targetProfile = (nextSource == "battery") ? powerConfig.batteryProfile : acProfile
                _ = curveEngine.setProfile(targetProfile)
                needsImmediateControlStep = true
            }
        }
        lock.unlock()
        wakeLoop()
    }

    public func computeControlInterval(now: Double = ProcessInfo.processInfo.systemUptime) -> Double {
        lock.lock()
        defer { lock.unlock() }
        return computeControlIntervalLocked(now: now)
    }

    private func computeControlIntervalLocked(now: Double) -> Double {
        if sleepState == "sleeping" {
            return 30.0
        }
        if sleepState == "dark_wake" {
            return curveEngine.emergencyActive ? 1.0 : 5.0
        }
        let temp = cachedTemps?.controlTemp ?? 0.0
        let delta = previousControlTemp.map { abs(temp - $0) } ?? 99.0
        let crit = alertsConfig.critTempThreshold
        let onBatteryOrLow = (powerSource == "battery" || lowPowerMode)

        if curveEngine.emergencyActive || temp >= (crit - 10.0) || delta >= 2.0 {
            return 1.0
        }
        if currentModeLocked() == "firmware" && temp < (crit - 15.0) {
            return onBatteryOrLow ? 4.0 : 3.0
        }
        if temp < 58.0 && delta < 1.5 {
            if onBatteryOrLow {
                return 2.5
            }
            return (now - lastFullStatusClientAt) < 5.0 ? 1.0 : 1.5
        }
        return onBatteryOrLow ? 1.5 : 1.0
    }

    public func controlStep(now: Double = ProcessInfo.processInfo.systemUptime) {
        lock.lock()
        defer { lock.unlock() }
        controlStepLocked(now: now)
    }

    private func controlStepLocked(now: Double) {
        if sleepState == "sleeping" {
            return
        }

        let temps = hardware.getTemperatures(source: sensorSource, includeAllSensors: false)
        previousControlTemp = cachedTemps?.controlTemp
        cachedTemps = temps

        let controlTemp = temps.controlTemp
        let curvePct: Double?
        lastFanTargetsRpm = [:]

        if sleepState == "dark_wake" {
            if controlTemp >= alertsConfig.critTempThreshold {
                curvePct = curveEngine.evaluate(currentTemp: controlTemp, now: now)
                for fan in hardware.fanDescriptors where fan.canWrite {
                    hardware.setFanPercent(fanId: fan.id, percent: 100.0)
                    lastFanTargetsRpm[fan.id] = fan.maxRpm
                }
            } else {
                curvePct = nil
                for fan in hardware.fanDescriptors where fan.canWrite {
                    hardware.setFanFirmwareAuto(fanId: fan.id)
                }
            }
        } else {
            curvePct = curveEngine.evaluate(currentTemp: controlTemp, now: now)
            for fan in hardware.fanDescriptors where fan.canWrite {
                if curveEngine.emergencyActive {
                    hardware.setFanPercent(fanId: fan.id, percent: 100.0)
                    lastFanTargetsRpm[fan.id] = fan.maxRpm
                } else if let manualPct = manualOverride[fan.id] {
                    hardware.setFanPercent(fanId: fan.id, percent: manualPct)
                    lastFanTargetsRpm[fan.id] = percentToRpm(manualPct, minRpm: fan.minRpm, maxRpm: fan.maxRpm)
                } else if let pct = curvePct {
                    hardware.setFanPercent(fanId: fan.id, percent: pct)
                    lastFanTargetsRpm[fan.id] = percentToRpm(pct, minRpm: fan.minRpm, maxRpm: fan.maxRpm)
                } else {
                    hardware.setFanFirmwareAuto(fanId: fan.id)
                }
            }
        }

        let fans = hardware.getFanStatuses()
        cachedFans = fans
        checkAlertsLocked(temps: temps, fans: fans, now: now)

        let primaryRpm = fans.first?.currentRpm ?? 0
        let sample = HistorySample(
            t: Int(Date().timeIntervalSince1970),
            cpu: temps.cpuTemp,
            gpu1: temps.gpuTemps.count > 0 ? temps.gpuTemps[0].temp : nil,
            gpu2: temps.gpuTemps.count > 1 ? temps.gpuTemps[1].temp : nil,
            ctrl: controlTemp,
            rpm: primaryRpm,
            targetPct: curvePct
        )
        history.append(sample)
        if history.count > 60 {
            history.removeFirst(history.count - 60)
        }
    }

    private func checkAlertsLocked(temps: TemperatureReport, fans: [FanStatus], now: Double) {
        guard alertsConfig.enabled else {
            consecutiveStallSamples.removeAll()
            activeAlerts = []
            return
        }

        var nextAlerts: [AlertItem] = []
        if temps.controlTemp >= alertsConfig.critTempThreshold {
            nextAlerts.append(
                AlertItem(
                    type: "critical_temp",
                    level: "critical",
                    title: "Critical Temperature",
                    message: String(
                        format: "Control temperature reached %.1f°C (limit %.1f°C). Fans forced to 100%%.",
                        temps.controlTemp,
                        alertsConfig.critTempThreshold
                    )
                )
            )
            if now - lastCritLogTime > 60.0 {
                lastCritLogTime = now
                fputs("[thermalctld] Critical temperature: \(temps.controlTemp)°C\n", stderr)
            }
        }

        let stallRpm = alertsConfig.fanStallRpm
        if stallRpm > 0 {
            for fan in fans {
                guard let curr = fan.currentRpm,
                      let expected = lastFanTargetsRpm[fan.id] ?? fan.targetRpm,
                      expected > stallRpm,
                      curr < stallRpm else {
                    consecutiveStallSamples[fan.id] = 0
                    continue
                }
                let samples = (consecutiveStallSamples[fan.id] ?? 0) + 1
                consecutiveStallSamples[fan.id] = samples
                guard samples >= Self.stallConfirmSamples else {
                    continue
                }
                nextAlerts.append(
                    AlertItem(
                        type: "fan_stall",
                        level: "warning",
                        title: "Fan Stall Detected",
                        message: "\(fan.label) reads \(curr) RPM (target \(expected) RPM)."
                    )
                )
                if now - lastStallLogTime > 60.0 {
                    lastStallLogTime = now
                    fputs("[thermalctld] Fan stall on \(fan.id): \(curr) RPM\n", stderr)
                }
            }
        } else {
            consecutiveStallSamples.removeAll()
        }

        activeAlerts = nextAlerts
    }

    private func buildStatusLocked(
        authorized: Bool,
        includeSensors: Bool = true,
        includeHistory: Bool = true,
        includeConflicts: Bool = true
    ) -> StatusData {
        let now = ProcessInfo.processInfo.systemUptime
        if includeSensors || includeHistory {
            lastFullStatusClientAt = now
        }

        let temps: TemperatureReport
        if includeSensors {
            if let cachedAll = cachedAllSensorsTemps, (now - cachedAllSensorsAt) < 1.0 {
                temps = cachedAll
            } else {
                let full = hardware.getTemperatures(source: sensorSource, includeAllSensors: true)
                cachedAllSensorsTemps = full
                cachedAllSensorsAt = now
                temps = full
            }
        } else if let cached = cachedTemps {
            temps = cached
        } else {
            let fast = hardware.getTemperatures(source: sensorSource, includeAllSensors: false)
            cachedTemps = fast
            temps = fast
        }

        let fans: [FanStatus]
        if !cachedFans.isEmpty {
            fans = cachedFans
        } else {
            let liveFans = hardware.getFanStatuses()
            cachedFans = liveFans
            fans = liveFans
        }

        let conflicts = includeConflicts ? hardware.checkConflictingServices(force: false) : []
        let targetPct = curveEngine.lastTargetPct
        let targetRpm: Int?
        if let pct = targetPct, let primary = fans.first {
            targetRpm = percentToRpm(pct, minRpm: primary.minRpm, maxRpm: primary.maxRpm)
        } else {
            targetRpm = nil
        }

        return StatusData(
            platform: hardware.platformName,
            machineModel: hardware.machineModel,
            daemonConnected: true,
            authorized: authorized,
            mode: currentModeLocked(),
            powerSource: powerSource,
            lowPowerMode: lowPowerMode,
            sleepState: sleepState,
            power: PowerStatus(
                batteryAutoProfileEnabled: powerConfig.batteryAutoProfileEnabled,
                batteryProfile: powerConfig.batteryProfile,
                acProfile: acProfile,
                autoProfileActive: autoProfileActiveLocked
            ),
            temperatures: temps,
            fans: fans,
            sensorSource: sensorSource,
            sensorSources: hardware.getSensorSources(gpuTemps: temps.gpuTemps),
            curve: curveEngine.snapshot(),
            calculatedTargetPct: targetPct,
            calculatedTargetRpm: targetRpm,
            manualOverrides: manualOverride,
            conflicts: conflicts,
            canControl: fans.contains { $0.canWrite },
            alerts: alertsConfig,
            activeAlerts: activeAlerts,
            history: includeHistory ? history : []
        )
    }

    private func buildSummaryLocked(authorized: Bool) -> SummaryData {
        let temps: TemperatureReport
        if let cached = cachedTemps {
            temps = cached
        } else {
            let fast = hardware.getTemperatures(source: sensorSource, includeAllSensors: false)
            cachedTemps = fast
            temps = fast
        }

        let fans: [FanStatus]
        if !cachedFans.isEmpty {
            fans = cachedFans
        } else {
            let liveFans = hardware.getFanStatuses()
            cachedFans = liveFans
            fans = liveFans
        }

        return SummaryData(
            daemonConnected: true,
            authorized: authorized,
            mode: currentModeLocked(),
            activeProfile: curveEngine.activeProfile,
            powerSource: powerSource,
            lowPowerMode: lowPowerMode,
            sleepState: sleepState,
            autoProfileActive: autoProfileActiveLocked,
            controlTemp: temps.controlTemp,
            cpuTemp: temps.cpuTemp,
            gpuTemps: temps.gpuTemps,
            fans: fans,
            manualOverrides: manualOverride,
            activeAlerts: activeAlerts
        )
    }

    public func handleRequest(_ rawJSON: Data, authorized: Bool) -> Data {
        func errorJSON(_ message: String, code: String? = nil) -> Data {
            let localEncoder = JSONEncoder()
            let resp = IPCResponse(status: "error", code: code, message: message)
            return (try? localEncoder.encode(resp)) ?? Data("{\"status\":\"error\"}".utf8)
        }

        guard let obj = try? JSONSerialization.jsonObject(with: rawJSON) as? [String: Any],
              let action = obj["action"] as? String else {
            return errorJSON("Invalid JSON request or missing action")
        }

        if !Self.readOnlyActions.contains(action) && !authorized {
            return errorJSON(
                "Permission denied: peer user is not authorized to change fan settings",
                code: "unauthorized"
            )
        }

        lock.lock()
        defer { lock.unlock() }

        switch action {
        case "status":
            let includeSensors = (obj["include_sensors"] as? Bool) ?? true
            let includeHistory = (obj["include_history"] as? Bool) ?? true
            let includeConflicts = (obj["include_conflicts"] as? Bool) ?? true
            let data = buildStatusLocked(
                authorized: authorized,
                includeSensors: includeSensors,
                includeHistory: includeHistory,
                includeConflicts: includeConflicts
            )
            let resp = IPCResponse(status: "ok", data: data)
            return (try? encoder.encode(resp)) ?? errorJSON("Failed to encode status")

        case "summary":
            let summary = buildSummaryLocked(authorized: authorized)
            let resp = IPCResponse(status: "ok", summary: summary)
            return (try? encoder.encode(resp)) ?? errorJSON("Failed to encode summary")

        case "get_history":
            let resp = IPCResponse(status: "ok", history: history)
            return (try? encoder.encode(resp)) ?? errorJSON("Failed to encode history")

        case "set_profile":
            guard let profile = obj["profile"] as? String, curveEngine.setProfile(profile) else {
                return errorJSON("Invalid profile")
            }
            manualOverride.removeAll()
            var cfg = configStore.config
            if powerConfig.batteryAutoProfileEnabled && powerSource == "battery" {
                sessionBatteryProfileOverridden = true
            } else {
                acProfile = profile
                sessionBatteryProfileOverridden = false
                cfg.activeProfile = profile
            }
            configStore.save(cfg)
            controlStepLocked(now: ProcessInfo.processInfo.systemUptime)
            let resp = IPCResponse(status: "ok", activeProfile: profile, mode: currentModeLocked())
            return (try? encoder.encode(resp)) ?? errorJSON("Encode error")

        case "set_sensor_source":
            guard let source = obj["source"] as? String, !source.isEmpty else {
                return errorJSON("Invalid sensor source")
            }
            sensorSource = source
            cachedAllSensorsTemps = nil
            var cfg = configStore.config
            cfg.sensorSource = source
            configStore.save(cfg)
            controlStepLocked(now: ProcessInfo.processInfo.systemUptime)
            let resp = IPCResponse(status: "ok")
            return (try? encoder.encode(resp)) ?? errorJSON("Encode error")

        case "set_custom_curve":
            guard let rawPts = obj["points"] as? [Any] else {
                return errorJSON("Missing custom curve points")
            }
            var parsed: [CurvePoint] = []
            for item in rawPts {
                if let pair = item as? [Any], pair.count >= 2,
                   let t = pair[0] as? NSNumber, let p = pair[1] as? NSNumber {
                    parsed.append(CurvePoint(temp: t.doubleValue, percent: p.doubleValue))
                } else if let dict = item as? [String: Any],
                          let t = dict["temp"] as? NSNumber, let p = dict["percent"] as? NSNumber {
                    parsed.append(CurvePoint(temp: t.doubleValue, percent: p.doubleValue))
                }
            }
            guard curveEngine.setCustomPoints(parsed, activate: true) else {
                return errorJSON("Custom curve requires at least two valid [temp, percent] points")
            }
            manualOverride.removeAll()
            var cfg = configStore.config
            cfg.customCurve = curveEngine.customPoints.map { [$0.temp, $0.percent] }
            if powerConfig.batteryAutoProfileEnabled && powerSource == "battery" {
                sessionBatteryProfileOverridden = true
            } else {
                acProfile = "custom"
                sessionBatteryProfileOverridden = false
                cfg.activeProfile = "custom"
            }
            configStore.save(cfg)
            controlStepLocked(now: ProcessInfo.processInfo.systemUptime)
            let resp = IPCResponse(status: "ok", activeProfile: "custom", mode: currentModeLocked())
            return (try? encoder.encode(resp)) ?? errorJSON("Encode error")

        case "set_tuning":
            guard let tuningDict = obj["tuning"] as? [String: Any] else {
                return errorJSON("Invalid tuning payload")
            }
            let next = TuningConfig(
                hysteresisDeadband: (tuningDict["hysteresis_deadband"] as? NSNumber)?.doubleValue ?? curveEngine.hysteresisDeadband,
                stepDownRate: (tuningDict["step_down_rate"] as? NSNumber)?.doubleValue ?? curveEngine.stepDownRate,
                smoothingWindowSec: (tuningDict["smoothing_window_sec"] as? NSNumber)?.intValue ?? curveEngine.smoothingWindowSec
            )
            curveEngine.updateTuning(next)
            var cfg = configStore.config
            cfg.tuning = TuningConfig(
                hysteresisDeadband: curveEngine.hysteresisDeadband,
                stepDownRate: curveEngine.stepDownRate,
                smoothingWindowSec: curveEngine.smoothingWindowSec
            )
            configStore.save(cfg)
            let resp = IPCResponse(status: "ok")
            return (try? encoder.encode(resp)) ?? errorJSON("Encode error")

        case "set_alerts":
            guard let alertDict = obj["alerts"] as? [String: Any] else {
                return errorJSON("Invalid alerts payload")
            }
            if let enabled = alertDict["enabled"] as? Bool {
                alertsConfig.enabled = enabled
            }
            if let crit = alertDict["crit_temp_threshold"] as? NSNumber {
                let clamped = clamp(crit.doubleValue, min: 50.0, max: 110.0)
                alertsConfig.critTempThreshold = clamped
                curveEngine.criticalTempThreshold = clamped
            }
            if let stall = alertDict["fan_stall_rpm"] as? NSNumber {
                alertsConfig.fanStallRpm = Int(clamp(stall.doubleValue, min: 0.0, max: 5000.0))
            }
            var cfg = configStore.config
            cfg.alerts = alertsConfig
            configStore.save(cfg)
            let resp = IPCResponse(status: "ok")
            return (try? encoder.encode(resp)) ?? errorJSON("Encode error")

        case "set_power":
            guard let powerDict = obj["power"] as? [String: Any] else {
                return errorJSON("Invalid power payload")
            }
            if let prof = powerDict["battery_profile"] as? String {
                guard FanProfile.validNames.contains(prof) else {
                    return errorJSON("Invalid battery profile: \(prof)")
                }
                powerConfig.batteryProfile = prof
            }
            if let enabled = powerDict["battery_auto_profile_enabled"] as? Bool {
                powerConfig.batteryAutoProfileEnabled = enabled
            }
            var cfg = configStore.config
            cfg.power = powerConfig
            cfg.activeProfile = acProfile
            configStore.save(cfg)

            sessionBatteryProfileOverridden = false
            if powerSource == "battery" && manualOverride.isEmpty {
                let targetProfile = powerConfig.batteryAutoProfileEnabled ? powerConfig.batteryProfile : acProfile
                _ = curveEngine.setProfile(targetProfile)
                controlStepLocked(now: ProcessInfo.processInfo.systemUptime)
            }
            let resp = IPCResponse(status: "ok", activeProfile: curveEngine.activeProfile, mode: currentModeLocked())
            return (try? encoder.encode(resp)) ?? errorJSON("Encode error")

        case "set_manual":
            let fanId = (obj["fan_id"] as? String) ?? "all"
            let pctNum = obj["percent"] as? NSNumber
            let rpmNum = obj["rpm"] as? NSNumber
            guard pctNum != nil || rpmNum != nil else {
                return errorJSON("Missing percent or rpm")
            }

            let targets = (fanId == "all")
                ? hardware.fanDescriptors
                : hardware.fanDescriptors.filter { $0.id == fanId }
            guard !targets.isEmpty else {
                return errorJSON("Unknown fan_id: \(fanId)")
            }

            for fan in targets {
                let targetPct: Double
                if let pct = pctNum?.doubleValue {
                    targetPct = (clamp(pct, min: 0.0, max: 100.0) * 10.0).rounded() / 10.0
                } else {
                    let rpmVal = rpmNum!.doubleValue
                    targetPct = (rpmToPercent(rpmVal, minRpm: fan.minRpm, maxRpm: fan.maxRpm) * 10.0).rounded() / 10.0
                }
                manualOverride[fan.id] = targetPct
            }
            controlStepLocked(now: ProcessInfo.processInfo.systemUptime)
            let resp = IPCResponse(status: "ok", mode: currentModeLocked())
            return (try? encoder.encode(resp)) ?? errorJSON("Encode error")

        case "reset_auto":
            manualOverride.removeAll()
            curveEngine.setProfile("firmware")
            var cfg = configStore.config
            if powerConfig.batteryAutoProfileEnabled && powerSource == "battery" {
                sessionBatteryProfileOverridden = true
            } else {
                acProfile = "firmware"
                sessionBatteryProfileOverridden = false
                cfg.activeProfile = "firmware"
            }
            configStore.save(cfg)
            controlStepLocked(now: ProcessInfo.processInfo.systemUptime)
            let resp = IPCResponse(status: "ok", activeProfile: "firmware", mode: "firmware")
            return (try? encoder.encode(resp)) ?? errorJSON("Encode error")

        default:
            return errorJSON("Unknown action: \(action)")
        }
    }

    private func setupSocket() throws {
        let dir = (socketPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        chmod(dir, daemonUID == 0 ? 0o755 : 0o700)

        if FileManager.default.fileExists(atPath: socketPath) {
            unlink(socketPath)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENAMETOOLONG))
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            rawBuf.copyBytes(from: bytes)
            rawBuf[bytes.count] = 0
        }

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0 else {
            let err = errno
            close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        // Socket permits local connections for read-only status; mutating IPC commands
        // require getpeereid authorization (root or admin/wheel member).
        chmod(socketPath, daemonUID == 0 ? 0o666 : 0o600)

        guard listen(fd, 16) == 0 else {
            let err = errno
            close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        serverFD = fd
    }

    private func serveClient(_ clientFD: Int32) {
        defer { close(clientFD) }
        // On macOS/BSD, accept() inherits O_NONBLOCK from the listening socket; clear it
        // so SO_RCVTIMEO/SO_SNDTIMEO govern blocking I/O cleanly.
        let curFlags = fcntl(clientFD, F_GETFL, 0)
        if curFlags >= 0 {
            _ = fcntl(clientFD, F_SETFL, curFlags & ~O_NONBLOCK)
        }
        var noSigPipe: Int32 = 1
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let peerUID = PeerAuth.peerUID(for: clientFD)
        let authorized = PeerAuth.isAuthorized(peerUID: peerUID, daemonUID: daemonUID)

        var reqData = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while reqData.count < Self.maxRequestBytes {
            let n = Darwin.read(clientFD, &buf, buf.count)
            if n <= 0 { break }
            reqData.append(contentsOf: buf[0..<n])
            if buf[0..<n].contains(0x0A) { break }
        }

        if let nl = reqData.firstIndex(of: 0x0A) {
            reqData = reqData.prefix(upTo: nl)
        }
        guard !reqData.isEmpty else { return }

        var resp = handleRequest(reqData, authorized: authorized)
        resp.append(0x0A)
        resp.withUnsafeBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            var sent = 0
            while sent < resp.count {
                let n = Darwin.write(clientFD, base.advanced(by: sent), resp.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    private func setupWakePipe() {
        var fds: [Int32] = [-1, -1]
        if pipe(&fds) == 0 {
            for fd in fds {
                let flags = fcntl(fd, F_GETFL, 0)
                if flags >= 0 {
                    _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
                }
            }
            wakeReadFD = fds[0]
            wakeWriteFD = fds[1]
        }
    }

    private func drainWakePipe() {
        guard wakeReadFD >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: 64)
        while Darwin.read(wakeReadFD, &buf, buf.count) > 0 {}
    }

    public func run(enableSystemPowerMonitor: Bool = true) throws {
        running = true
        defer { stop() }
        setupWakePipe()
        try setupSocket()

        if enableSystemPowerMonitor {
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            powerMonitorHandle = csmc_power_monitor_start(daemonPowerCallback, ctx)
            lowPowerObserver = NotificationCenter.default.addObserver(
                forName: Notification.Name.NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                let onBattery = (csmc_is_on_battery() == 1)
                let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                self?.handlePowerSourceChanged(onBattery: onBattery, lowPowerMode: lowPower)
            }
        }

        fputs("[thermalctld] Active on \(socketPath) (profile=\(curveEngine.activeProfile))\n", stdout)
        fflush(stdout)

        var lastControlTime: Double = 0
        var lastWallTime: Double = Date().timeIntervalSince1970
        var lastMonoTime: Double = ProcessInfo.processInfo.systemUptime

        while running {
            let wallNow = Date().timeIntervalSince1970
            let monoNow = ProcessInfo.processInfo.systemUptime
            let wallDelta = wallNow - lastWallTime
            let monoDelta = monoNow - lastMonoTime
            if wallDelta - monoDelta > 15.0 {
                lock.lock()
                let wasAwake = (sleepState == "awake")
                lock.unlock()
                if wasAwake {
                    handleSystemDidWake(isDarkWake: enableSystemPowerMonitor ? (csmc_is_dark_wake() == 1) : false)
                }
            }
            lastWallTime = wallNow
            lastMonoTime = monoNow

            lock.lock()
            let sleeping = (sleepState == "sleeping")
            let immediate = needsImmediateControlStep
            let interval = computeControlIntervalLocked(now: monoNow)
            lock.unlock()

            if !sleeping && (immediate || lastControlTime == 0 || (monoNow - lastControlTime) >= interval) {
                controlStep(now: monoNow)
                lastControlTime = monoNow
                lock.lock()
                needsImmediateControlStep = false
                lock.unlock()
            }

            lock.lock()
            let nextInterval = computeControlIntervalLocked(now: ProcessInfo.processInfo.systemUptime)
            lock.unlock()
            let remaining = max(0.05, (lastControlTime + nextInterval) - ProcessInfo.processInfo.systemUptime)
            let waitMs = Int32(min(remaining * 1000.0, 30000.0))

            var pfds: [pollfd] = [pollfd(fd: serverFD, events: Int16(POLLIN), revents: 0)]
            if wakeReadFD >= 0 {
                pfds.append(pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0))
            }
            let ready = poll(&pfds, nfds_t(pfds.count), waitMs)
            if ready > 0 {
                if pfds.count > 1 && (pfds[1].revents & Int16(POLLIN)) != 0 {
                    drainWakePipe()
                }
                if (pfds[0].revents & Int16(POLLIN)) != 0 {
                    let clientFD = accept(serverFD, nil, nil)
                    if clientFD >= 0 {
                        serveClient(clientFD)
                    }
                }
            }
        }
    }

    public func requestStop() {
        running = false
        wakeLoop()
    }

    public func stop() {
        running = false
        if let obs = lowPowerObserver {
            NotificationCenter.default.removeObserver(obs)
            lowPowerObserver = nil
        }
        if let handle = powerMonitorHandle {
            csmc_power_monitor_stop(handle)
            powerMonitorHandle = nil
        }
        hardware.restoreFailsafe()
        if wakeReadFD >= 0 {
            close(wakeReadFD)
            wakeReadFD = -1
        }
        if wakeWriteFD >= 0 {
            close(wakeWriteFD)
            wakeWriteFD = -1
        }
        if serverFD >= 0 {
            close(serverFD)
            serverFD = -1
        }
        if FileManager.default.fileExists(atPath: socketPath) {
            unlink(socketPath)
        }
    }
}
