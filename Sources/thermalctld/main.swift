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
