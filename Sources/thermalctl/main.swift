import Foundation
import ThermalCtlCore

func printUsage() {
    let usage = """
    Usage: thermalctl [--socket PATH] <command> [options]

    Commands:
      status [--json]                  Show fan speeds, temperatures, and daemon state
      set-profile <name>               Switch profile (firmware|quiet|balanced|performance|maximum|custom)
      set-rpm <rpm> [--fan ID]         Lock fan speed to a fixed RPM
      set-percent <0-100> [--fan ID]   Lock fan speed to a percentage
      auto                             Restore hardware firmware fan control
      probe-smc                        Read live AppleSMC fans and temperature sensors directly
    """
    print(usage)
}

func formatStatus(_ status: StatusData) -> String {
    var lines: [String] = []
    let daemonState = status.daemonConnected ? "connected" : "disconnected (read-only)"
    lines.append("Host:          \(status.machineModel) (\(status.platform))")
    lines.append("Daemon:        \(daemonState)")
    lines.append("Mode:          \(status.mode) (profile: \(status.curve.activeProfile))")

    if status.fans.isEmpty {
        lines.append("Fans:          none detected")
    }
    for fan in status.fans {
        let ctl = fan.manualMode ? "manual" : "firmware"
        let curr = fan.currentRpm.map { "\($0) RPM" } ?? "N/A"
        let tgt = fan.targetRpm.map { "\($0) RPM" } ?? "N/A"
        lines.append(
            String(
                format: "Fan:           %@ (%@, %@, %@) - %@ (%.0f%%, target %@, range %d-%d RPM)",
                fan.label, fan.id, fan.driver, ctl, curr, fan.percent, tgt, fan.minRpm, fan.maxRpm
            )
        )
    }

    let temps = status.temperatures
    lines.append(String(format: "Control Temp:  %.1f °C (source: %@)", temps.controlTemp, temps.source))
    lines.append(String(format: "CPU Temp:      %.1f °C (%@)", temps.cpuTemp, temps.cpuLabel))
    for gpu in temps.gpuTemps {
        lines.append(String(format: "GPU Temp:      %@: %.1f °C", gpu.name, gpu.temp))
    }
    if !status.conflicts.isEmpty {
        lines.append("Conflicts:     \(status.conflicts.joined(separator: ", "))")
    }
    for alert in status.activeAlerts {
        lines.append("Alert [\(alert.level)]: \(alert.title): \(alert.message)")
    }
    return lines.joined(separator: "\n")
}

var socketPath: String?
var positional: [String] = []
var asJSON = false
var fanId = "all"

var i = 1
let args = CommandLine.arguments
while i < args.count {
    switch args[i] {
    case "--socket":
        if i + 1 < args.count {
            socketPath = args[i + 1]
            i += 1
        }
    case "--json":
        asJSON = true
    case "--fan":
        if i + 1 < args.count {
            fanId = args[i + 1]
            i += 1
        }
    case "-h", "--help":
        printUsage()
        exit(0)
    default:
        positional.append(args[i])
    }
    i += 1
}

let command = positional.first ?? "status"
let client = UnixIPCClient(socketPath: socketPath)

switch command {
case "status":
    let status = client.getStatus()
    if asJSON {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(status), let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    } else {
        print(formatStatus(status))
    }

case "probe-smc":
    let smc = AppleSMCBackend()
    guard smc.isConnected else {
        fputs("Failed to open AppleSMC IOKit service.\n", stderr)
        exit(1)
    }
    print("Model: \(smc.machineModel)")
    for fan in smc.getFanStatuses() {
        let curr = fan.currentRpm.map { "\($0)" } ?? "N/A"
        let tgt = fan.targetRpm.map { "\($0)" } ?? "N/A"
        let mode = fan.manualMode ? "manual" : "firmware"
        print("Fan \(fan.id) [\(fan.label)]: \(curr) RPM (target \(tgt), range \(fan.minRpm)-\(fan.maxRpm), \(mode))")
    }
    let temps = smc.getTemperatures(source: "max")
    print(String(format: "CPU: %.1f °C (%@)", temps.cpuTemp, temps.cpuLabel))
    for g in temps.gpuTemps {
        print(String(format: "GPU: %.1f °C (%@)", g.temp, g.name))
    }
    print("Sensors (\(temps.sensors.count)):")
    for s in temps.sensors {
        let keyCol = s.id.padding(toLength: 5, withPad: " ", startingAt: 0)
        let lblCol = s.label.padding(toLength: 26, withPad: " ", startingAt: 0)
        print(String(format: "  %@ %@ %.1f °C", keyCol, lblCol, s.temp))
    }

case "set-profile":
    guard positional.count >= 2 else {
        fputs("Missing profile name.\n", stderr)
        exit(2)
    }
    let name = positional[1]
    if client.setProfile(name) {
        print("Profile set to \(name)")
    } else {
        fputs("Failed to set profile: \(client.lastError ?? "unknown error")\n", stderr)
        exit(1)
    }

case "set-rpm":
    guard positional.count >= 2, let rpm = Int(positional[1]) else {
        fputs("Missing valid RPM integer.\n", stderr)
        exit(2)
    }
    if client.setManualRpm(fanId: fanId, rpm: rpm) {
        print("Manual speed set to \(rpm) RPM (\(fanId))")
    } else {
        fputs("Failed to set RPM: \(client.lastError ?? "unknown error")\n", stderr)
        exit(1)
    }

case "set-percent":
    guard positional.count >= 2, let pct = Double(positional[1]) else {
        fputs("Missing valid percentage (0-100).\n", stderr)
        exit(2)
    }
    if client.setManualPercent(fanId: fanId, percent: pct) {
        print(String(format: "Manual speed set to %.1f%% (%@)", pct, fanId))
    } else {
        fputs("Failed to set percent: \(client.lastError ?? "unknown error")\n", stderr)
        exit(1)
    }

case "auto":
    if client.resetAuto() {
        print("Hardware firmware fan control restored")
    } else {
        fputs("Failed to restore firmware control: \(client.lastError ?? "unknown error")\n", stderr)
        exit(1)
    }

default:
    printUsage()
    exit(2)
}
