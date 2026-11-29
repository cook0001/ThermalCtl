import Darwin
import Dispatch
import Foundation
import ThermalCtlCore

signal(SIGPIPE, SIG_IGN)
signal(SIGINT, SIG_IGN)
signal(SIGTERM, SIG_IGN)

var socketOverride: String?
var configOverride: String?

var idx = 1
let args = CommandLine.arguments
while idx < args.count {
    switch args[idx] {
    case "--socket":
        if idx + 1 < args.count {
            socketOverride = args[idx + 1]
            idx += 1
        }
    case "--config":
        if idx + 1 < args.count {
            configOverride = args[idx + 1]
            idx += 1
        }
    default:
        break
    }
    idx += 1
}

let controller = DaemonController(socketPath: socketOverride, configPath: configOverride)

let sigInt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
sigInt.setEventHandler {
    controller.requestStop()
}
sigInt.resume()

let sigTerm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
sigTerm.setEventHandler {
    controller.requestStop()
}
sigTerm.resume()

do {
    try controller.run()
} catch {
    fputs("[thermalctld] Fatal error: \(error.localizedDescription)\n", stderr)
    controller.stop()
    exit(1)
}
