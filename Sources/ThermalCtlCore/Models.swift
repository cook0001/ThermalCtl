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

public struct CurvePoint: Codable, Equatable, Hashable, Identifiable {
    public var temp: Double
    public var percent: Double

    public var id: String { "\(temp)-\(percent)" }

    public init(temp: Double, percent: Double) {
        self.temp = temp
        self.percent = percent
    }
}

public struct TuningConfig: Codable, Equatable {
    public var hysteresisDeadband: Double
    public var stepDownRate: Double
    public var smoothingWindowSec: Int
    public var criticalTemp: Double?

    enum CodingKeys: String, CodingKey {
        case hysteresisDeadband = "hysteresis_deadband"
        case stepDownRate = "step_down_rate"
        case smoothingWindowSec = "smoothing_window_sec"
        case criticalTemp = "critical_temp"
    }

    public init(
        hysteresisDeadband: Double = 2.0,
        stepDownRate: Double = 3.0,
        smoothingWindowSec: Int = 2,
        criticalTemp: Double? = nil
    ) {
        self.hysteresisDeadband = hysteresisDeadband
        self.stepDownRate = stepDownRate
        self.smoothingWindowSec = smoothingWindowSec
        self.criticalTemp = criticalTemp
    }
}

public struct AlertsConfig: Codable, Equatable {
    public var enabled: Bool
    public var critTempThreshold: Double
    public var fanStallRpm: Int

    enum CodingKeys: String, CodingKey {
        case enabled
        case critTempThreshold = "crit_temp_threshold"
        case fanStallRpm = "fan_stall_rpm"
    }

    public init(enabled: Bool = true, critTempThreshold: Double = 84.0, fanStallRpm: Int = 250) {
        self.enabled = enabled
        self.critTempThreshold = critTempThreshold
        self.fanStallRpm = fanStallRpm
    }
}

public struct PowerConfig: Codable, Equatable {
    public var batteryAutoProfileEnabled: Bool
    public var batteryProfile: String

    enum CodingKeys: String, CodingKey {
        case batteryAutoProfileEnabled = "battery_auto_profile_enabled"
        case batteryProfile = "battery_profile"
    }

    public init(batteryAutoProfileEnabled: Bool = false, batteryProfile: String = "quiet") {
        self.batteryAutoProfileEnabled = batteryAutoProfileEnabled
        self.batteryProfile = batteryProfile
    }
}

public struct PowerStatus: Codable, Equatable {
    public var batteryAutoProfileEnabled: Bool
    public var batteryProfile: String
    public var acProfile: String
    public var autoProfileActive: Bool

    enum CodingKeys: String, CodingKey {
        case batteryAutoProfileEnabled = "battery_auto_profile_enabled"
        case batteryProfile = "battery_profile"
        case acProfile = "ac_profile"
        case autoProfileActive = "auto_profile_active"
    }

    public init(
        batteryAutoProfileEnabled: Bool = false,
        batteryProfile: String = "quiet",
        acProfile: String = "balanced",
        autoProfileActive: Bool = false
    ) {
        self.batteryAutoProfileEnabled = batteryAutoProfileEnabled
        self.batteryProfile = batteryProfile
        self.acProfile = acProfile
        self.autoProfileActive = autoProfileActive
    }
}

public struct ThermalConfig: Codable, Equatable {
    public var version: Int
    public var activeProfile: String
    public var sensorSource: String
    public var tuning: TuningConfig
    public var alerts: AlertsConfig
    public var power: PowerConfig
    public var customCurve: [[Double]]

    enum CodingKeys: String, CodingKey {
        case version
        case activeProfile = "active_profile"
        case sensorSource = "sensor_source"
        case tuning
        case alerts
        case power
        case customCurve = "custom_curve"
    }

    public static let currentVersion = 2

    public init(
        version: Int = currentVersion,
        activeProfile: String = "balanced",
        sensorSource: String = "max",
        tuning: TuningConfig = TuningConfig(),
        alerts: AlertsConfig = AlertsConfig(),
        power: PowerConfig = PowerConfig(),
        customCurve: [[Double]] = [
            [40.0, 5.0],
            [55.0, 19.0],
            [65.0, 42.0],
            [75.0, 73.0],
            [82.0, 100.0],
        ]
    ) {
        self.version = version
        self.activeProfile = activeProfile
        self.sensorSource = sensorSource
        self.tuning = tuning
        self.alerts = alerts
        self.power = power
        self.customCurve = customCurve
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = ThermalConfig.defaults
        self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? def.version
        self.activeProfile = try c.decodeIfPresent(String.self, forKey: .activeProfile) ?? def.activeProfile
        self.sensorSource = try c.decodeIfPresent(String.self, forKey: .sensorSource) ?? def.sensorSource
        self.tuning = try c.decodeIfPresent(TuningConfig.self, forKey: .tuning) ?? def.tuning
        self.alerts = try c.decodeIfPresent(AlertsConfig.self, forKey: .alerts) ?? def.alerts
        self.power = try c.decodeIfPresent(PowerConfig.self, forKey: .power) ?? def.power
        self.customCurve = try c.decodeIfPresent([[Double]].self, forKey: .customCurve) ?? def.customCurve
    }

    public static var defaults: ThermalConfig {
        ThermalConfig()
    }
}

public struct FanStatus: Codable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var driver: String
    public var currentRpm: Int?
    public var targetRpm: Int?
    public var minRpm: Int
    public var maxRpm: Int
    public var percent: Double
    public var manualMode: Bool
    public var canWrite: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case label
        case driver
        case currentRpm = "current_rpm"
        case targetRpm = "target_rpm"
        case minRpm = "min_rpm"
        case maxRpm = "max_rpm"
        case percent
        case manualMode = "manual_mode"
        case canWrite = "can_write"
    }

    public init(
        id: String,
        label: String,
        driver: String,
        currentRpm: Int?,
        targetRpm: Int?,
        minRpm: Int,
        maxRpm: Int,
        percent: Double,
        manualMode: Bool,
        canWrite: Bool
    ) {
        self.id = id
        self.label = label
        self.driver = driver
        self.currentRpm = currentRpm
        self.targetRpm = targetRpm
        self.minRpm = minRpm
        self.maxRpm = maxRpm
        self.percent = percent
        self.manualMode = manualMode
        self.canWrite = canWrite
    }
}

public struct GpuReading: Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var temp: Double

    public init(id: String, name: String, temp: Double) {
        self.id = id
        self.name = name
        self.temp = temp
    }
}

public struct SensorReading: Codable, Equatable, Identifiable {
    public var id: String
    public var chip: String
    public var label: String
    public var temp: Double
    public var crit: Double?

    public init(id: String, chip: String, label: String, temp: Double, crit: Double? = nil) {
        self.id = id
        self.chip = chip
        self.label = label
        self.temp = temp
        self.crit = crit
    }
}

public struct SensorSourceOption: Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var desc: String

    public init(id: String, name: String, desc: String) {
        self.id = id
        self.name = name
        self.desc = desc
    }
}

public struct TemperatureReport: Codable, Equatable {
    public var controlTemp: Double
    public var source: String
    public var cpuTemp: Double
    public var cpuLabel: String
    public var cpuCores: [Double]
    public var gpuTemps: [GpuReading]
    public var sensors: [SensorReading]

    enum CodingKeys: String, CodingKey {
        case controlTemp = "control_temp"
        case source
        case cpuTemp = "cpu_temp"
        case cpuLabel = "cpu_label"
        case cpuCores = "cpu_cores"
        case gpuTemps = "gpu_temps"
        case sensors
    }

    public init(
        controlTemp: Double,
        source: String,
        cpuTemp: Double,
        cpuLabel: String,
        cpuCores: [Double],
        gpuTemps: [GpuReading],
        sensors: [SensorReading]
    ) {
        self.controlTemp = controlTemp
        self.source = source
        self.cpuTemp = cpuTemp
        self.cpuLabel = cpuLabel
        self.cpuCores = cpuCores
        self.gpuTemps = gpuTemps
        self.sensors = sensors
    }
}

public struct CurveSnapshot: Codable, Equatable {
    public var activeProfile: String
    public var tuning: TuningConfig
    public var profiles: [String: [CurvePoint]]
    public var customPoints: [CurvePoint]

    enum CodingKeys: String, CodingKey {
        case activeProfile = "active_profile"
        case tuning
        case profiles
        case customPoints = "custom_points"
    }
}

public struct AlertItem: Codable, Equatable, Identifiable {
    public var type: String
    public var level: String
    public var title: String
    public var message: String

    public var id: String { "\(type):\(message)" }

    public init(type: String, level: String, title: String, message: String) {
        self.type = type
        self.level = level
        self.title = title
        self.message = message
    }
}

public struct HistorySample: Codable, Equatable, Identifiable {
    public var t: Int
    public var cpu: Double
    public var gpu1: Double?
    public var gpu2: Double?
    public var ctrl: Double
    public var rpm: Int
    public var targetPct: Double?

    public var id: Int { t }

    enum CodingKeys: String, CodingKey {
        case t
        case cpu
        case gpu1
        case gpu2
        case ctrl
        case rpm
        case targetPct = "target_pct"
    }

    public init(t: Int, cpu: Double, gpu1: Double?, gpu2: Double?, ctrl: Double, rpm: Int, targetPct: Double?) {
        self.t = t
        self.cpu = cpu
        self.gpu1 = gpu1
        self.gpu2 = gpu2
        self.ctrl = ctrl
        self.rpm = rpm
        self.targetPct = targetPct
    }
}

public struct StatusData: Codable, Equatable {
    public var platform: String
    public var machineModel: String
    public var daemonConnected: Bool
    public var authorized: Bool
    public var mode: String
    public var powerSource: String
    public var lowPowerMode: Bool
    public var sleepState: String
    public var power: PowerStatus
    public var temperatures: TemperatureReport
    public var fans: [FanStatus]
    public var sensorSource: String
    public var sensorSources: [SensorSourceOption]
    public var curve: CurveSnapshot
    public var calculatedTargetPct: Double?
    public var calculatedTargetRpm: Int?
    public var manualOverrides: [String: Double]
    public var conflicts: [String]
    public var canControl: Bool
    public var alerts: AlertsConfig
    public var activeAlerts: [AlertItem]
    public var history: [HistorySample]

    enum CodingKeys: String, CodingKey {
        case platform
        case machineModel = "machine_model"
        case daemonConnected = "daemon_connected"
        case authorized
        case mode
        case powerSource = "power_source"
        case lowPowerMode = "low_power_mode"
        case sleepState = "sleep_state"
        case power
        case temperatures
        case fans
        case sensorSource = "sensor_source"
        case sensorSources = "sensor_sources"
        case curve
        case calculatedTargetPct = "calculated_target_pct"
        case calculatedTargetRpm = "calculated_target_rpm"
        case manualOverrides = "manual_overrides"
        case conflicts
        case canControl = "can_control"
        case alerts
        case activeAlerts = "active_alerts"
        case history
    }

    public init(
        platform: String,
        machineModel: String,
        daemonConnected: Bool,
        authorized: Bool,
        mode: String,
        powerSource: String = "ac",
        lowPowerMode: Bool = false,
        sleepState: String = "awake",
        power: PowerStatus = PowerStatus(),
        temperatures: TemperatureReport,
        fans: [FanStatus],
        sensorSource: String,
        sensorSources: [SensorSourceOption],
        curve: CurveSnapshot,
        calculatedTargetPct: Double?,
        calculatedTargetRpm: Int?,
        manualOverrides: [String: Double],
        conflicts: [String],
        canControl: Bool,
        alerts: AlertsConfig,
        activeAlerts: [AlertItem],
        history: [HistorySample]
    ) {
        self.platform = platform
        self.machineModel = machineModel
        self.daemonConnected = daemonConnected
        self.authorized = authorized
        self.mode = mode
        self.powerSource = powerSource
        self.lowPowerMode = lowPowerMode
        self.sleepState = sleepState
        self.power = power
        self.temperatures = temperatures
        self.fans = fans
        self.sensorSource = sensorSource
        self.sensorSources = sensorSources
        self.curve = curve
        self.calculatedTargetPct = calculatedTargetPct
        self.calculatedTargetRpm = calculatedTargetRpm
        self.manualOverrides = manualOverrides
        self.conflicts = conflicts
        self.canControl = canControl
        self.alerts = alerts
        self.activeAlerts = activeAlerts
        self.history = history
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        platform = try c.decode(String.self, forKey: .platform)
        machineModel = try c.decode(String.self, forKey: .machineModel)
        daemonConnected = try c.decode(Bool.self, forKey: .daemonConnected)
        authorized = try c.decode(Bool.self, forKey: .authorized)
        mode = try c.decode(String.self, forKey: .mode)
        powerSource = try c.decodeIfPresent(String.self, forKey: .powerSource) ?? "ac"
        lowPowerMode = try c.decodeIfPresent(Bool.self, forKey: .lowPowerMode) ?? false
        sleepState = try c.decodeIfPresent(String.self, forKey: .sleepState) ?? "awake"
        power = try c.decodeIfPresent(PowerStatus.self, forKey: .power) ?? PowerStatus()
        temperatures = try c.decode(TemperatureReport.self, forKey: .temperatures)
        fans = try c.decode([FanStatus].self, forKey: .fans)
        sensorSource = try c.decode(String.self, forKey: .sensorSource)
        sensorSources = try c.decode([SensorSourceOption].self, forKey: .sensorSources)
        curve = try c.decode(CurveSnapshot.self, forKey: .curve)
        calculatedTargetPct = try c.decodeIfPresent(Double.self, forKey: .calculatedTargetPct)
        calculatedTargetRpm = try c.decodeIfPresent(Int.self, forKey: .calculatedTargetRpm)
        manualOverrides = try c.decode([String: Double].self, forKey: .manualOverrides)
        conflicts = try c.decode([String].self, forKey: .conflicts)
        canControl = try c.decode(Bool.self, forKey: .canControl)
        alerts = try c.decode(AlertsConfig.self, forKey: .alerts)
        activeAlerts = try c.decode([AlertItem].self, forKey: .activeAlerts)
        history = try c.decode([HistorySample].self, forKey: .history)
    }
}

public struct SummaryData: Codable, Equatable {
    public var daemonConnected: Bool
    public var authorized: Bool
    public var mode: String
    public var activeProfile: String
    public var powerSource: String
    public var lowPowerMode: Bool
    public var sleepState: String
    public var autoProfileActive: Bool
    public var controlTemp: Double
    public var cpuTemp: Double
    public var gpuTemps: [GpuReading]
    public var fans: [FanStatus]
    public var manualOverrides: [String: Double]
    public var activeAlerts: [AlertItem]

    enum CodingKeys: String, CodingKey {
        case daemonConnected = "daemon_connected"
        case authorized
        case mode
        case activeProfile = "active_profile"
        case powerSource = "power_source"
        case lowPowerMode = "low_power_mode"
        case sleepState = "sleep_state"
        case autoProfileActive = "auto_profile_active"
        case controlTemp = "control_temp"
        case cpuTemp = "cpu_temp"
        case gpuTemps = "gpu_temps"
        case fans
        case manualOverrides = "manual_overrides"
        case activeAlerts = "active_alerts"
    }

    public init(
        daemonConnected: Bool,
        authorized: Bool,
        mode: String,
        activeProfile: String,
        powerSource: String,
        lowPowerMode: Bool,
        sleepState: String,
        autoProfileActive: Bool,
        controlTemp: Double,
        cpuTemp: Double,
        gpuTemps: [GpuReading],
        fans: [FanStatus],
        manualOverrides: [String: Double],
        activeAlerts: [AlertItem]
    ) {
        self.daemonConnected = daemonConnected
        self.authorized = authorized
        self.mode = mode
        self.activeProfile = activeProfile
        self.powerSource = powerSource
        self.lowPowerMode = lowPowerMode
        self.sleepState = sleepState
        self.autoProfileActive = autoProfileActive
        self.controlTemp = controlTemp
        self.cpuTemp = cpuTemp
        self.gpuTemps = gpuTemps
        self.fans = fans
        self.manualOverrides = manualOverrides
        self.activeAlerts = activeAlerts
    }
}

public struct IPCResponse: Codable {
    public var status: String
    public var code: String?
    public var message: String?
    public var data: StatusData?
    public var summary: SummaryData?
    public var history: [HistorySample]?
    public var activeProfile: String?
    public var mode: String?

    enum CodingKeys: String, CodingKey {
        case status
        case code
        case message
        case data
        case summary
        case history
        case activeProfile = "active_profile"
        case mode
    }
}
