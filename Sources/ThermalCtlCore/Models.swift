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

public struct ThermalConfig: Codable, Equatable {
    public var version: Int
    public var activeProfile: String
    public var sensorSource: String
    public var tuning: TuningConfig
    public var alerts: AlertsConfig
    public var customCurve: [[Double]]

    enum CodingKeys: String, CodingKey {
        case version
        case activeProfile = "active_profile"
        case sensorSource = "sensor_source"
        case tuning
        case alerts
        case customCurve = "custom_curve"
    }

    public static let currentVersion = 2

    public static var defaults: ThermalConfig {
        ThermalConfig(
            version: currentVersion,
            activeProfile: "balanced",
            sensorSource: "max",
            tuning: TuningConfig(),
            alerts: AlertsConfig(),
            customCurve: [
                [40.0, 5.0],
                [55.0, 19.0],
                [65.0, 42.0],
                [75.0, 73.0],
                [82.0, 100.0],
            ]
        )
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
}

public struct IPCResponse: Codable {
    public var status: String
    public var code: String?
    public var message: String?
    public var data: StatusData?
    public var history: [HistorySample]?
    public var activeProfile: String?
    public var mode: String?

    enum CodingKeys: String, CodingKey {
        case status
        case code
        case message
        case data
        case history
        case activeProfile = "active_profile"
        case mode
    }
}
