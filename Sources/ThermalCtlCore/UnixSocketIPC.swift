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

public enum SocketPaths {
    public static let systemSocket = "/var/run/thermalctl/daemon.sock"

    public static func defaultDaemonSocketPath() -> String {
        if let env = ProcessInfo.processInfo.environment["THERMALCTL_SOCKET"], !env.isEmpty {
            return env
        }
        if geteuid() == 0 {
            return systemSocket
        }
        return "\(NSHomeDirectory())/Library/Caches/ThermalCtl/daemon.sock"
    }

    public static func candidateSockets(explicit: String? = nil) -> [String] {
        if let explicit, !explicit.isEmpty {
            return [explicit]
        }
        var paths: [String] = []
        if let env = ProcessInfo.processInfo.environment["THERMALCTL_SOCKET"], !env.isEmpty {
            paths.append(env)
        }
        paths.append(systemSocket)
        paths.append("\(NSHomeDirectory())/Library/Caches/ThermalCtl/daemon.sock")
        return paths
    }
}

public enum PeerAuth {
    private static let allowedGroups = ["admin", "wheel"]

    public static func peerUID(for fd: Int32) -> uid_t? {
        var euid: uid_t = 0
        var egid: gid_t = 0
        if getpeereid(fd, &euid, &egid) == 0 {
            return euid
        }
        return nil
    }

    public static func isAuthorized(peerUID: uid_t?, daemonUID: uid_t = geteuid()) -> Bool {
        guard let uid = peerUID else { return false }
        if uid == 0 || uid == daemonUID { return true }

        if let envUids = ProcessInfo.processInfo.environment["THERMALCTL_ALLOWED_UIDS"] {
            let tokens = envUids.split { $0 == "," || $0 == " " }
            for token in tokens {
                if let parsed = uid_t(token), parsed == uid {
                    return true
                }
            }
        }

        var pwd = passwd()
        var pwBuf = [CChar](repeating: 0, count: 4096)
        var pwResult: UnsafeMutablePointer<passwd>?
        guard getpwuid_r(uid, &pwd, &pwBuf, pwBuf.count, &pwResult) == 0,
              let pw = pwResult,
              let namePtr = pw.pointee.pw_name else {
            return false
        }
        let username = String(cString: namePtr)
        let primaryGid = pw.pointee.pw_gid

        for gname in allowedGroups {
            var grp = group()
            var grResult: UnsafeMutablePointer<group>?
            var bufSize = 4096
            var grBuf = [CChar](repeating: 0, count: bufSize)
            var rc = getgrnam_r(gname, &grp, &grBuf, bufSize, &grResult)
            while rc == ERANGE && bufSize < 262144 {
                bufSize *= 2
                grBuf = [CChar](repeating: 0, count: bufSize)
                rc = getgrnam_r(gname, &grp, &grBuf, bufSize, &grResult)
            }
            guard rc == 0, let gr = grResult else { continue }
            if primaryGid == gr.pointee.gr_gid {
                return true
            }
            if var members = gr.pointee.gr_mem {
                while let mPtr = members.pointee {
                    if String(cString: mPtr) == username {
                        return true
                    }
                    members = members.advanced(by: 1)
                }
            }
        }
        return false
    }
}

public final class UnixIPCClient: @unchecked Sendable {
    public let socketPath: String?
    private let lock = NSLock()
    private var _lastError: String?

    public var lastError: String? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _lastError
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _lastError = newValue
        }
    }

    public init(socketPath: String? = nil) {
        self.socketPath = socketPath
    }

    private func existingCandidateSockets() -> [String] {
        SocketPaths.candidateSockets(explicit: socketPath).filter {
            FileManager.default.fileExists(atPath: $0)
        }
    }

    public func sendRequest(_ payload: [String: Any], timeoutSeconds: Int = 1) -> IPCResponse? {
        lastError = nil
        let candidates = existingCandidateSockets()
        guard !candidates.isEmpty else {
            lastError = "Daemon socket not found"
            return nil
        }

        guard var reqData = try? JSONSerialization.data(withJSONObject: payload) else {
            lastError = "Failed to encode IPC request"
            return nil
        }
        reqData.append(0x0A)

        var lastFailure = "Daemon socket not found"
        for path in candidates {
            let result = sendRequest(reqData, toSocketPath: path, timeoutSeconds: timeoutSeconds)
            if let resp = result.response {
                lastError = result.error
                return resp
            }
            if let err = result.error {
                lastFailure = err
            }
            if !result.shouldTryNextCandidate {
                break
            }
        }

        lastError = lastFailure
        return nil
    }

    private func sendRequest(
        _ reqData: Data,
        toSocketPath path: String,
        timeoutSeconds: Int
    ) -> (response: IPCResponse?, error: String?, shouldTryNextCandidate: Bool) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return (nil, "Failed to create Unix socket", false)
        }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < maxLen else {
            return (nil, "Socket path too long", true)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            rawBuf.copyBytes(from: pathBytes)
            rawBuf[pathBytes.count] = 0
        }

        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRes == 0 else {
            let errStr = String(cString: strerror(errno))
            return (nil, "Failed to connect to daemon (\(errStr))", true)
        }

        let writeOk = reqData.withUnsafeBytes { buf -> Bool in
            guard let base = buf.baseAddress else { return false }
            var sent = 0
            while sent < reqData.count {
                let n = Darwin.write(fd, base.advanced(by: sent), reqData.count - sent)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
        guard writeOk else {
            return (nil, "Failed writing IPC request", false)
        }

        var readBuffer = [UInt8](repeating: 0, count: 16384)
        var responseData = Data()
        while responseData.count < 512 * 1024 {
            let n = Darwin.read(fd, &readBuffer, readBuffer.count)
            if n <= 0 { break }
            responseData.append(contentsOf: readBuffer[0..<n])
            if readBuffer[0..<n].contains(0x0A) { break }
        }

        if let nlIndex = responseData.firstIndex(of: 0x0A) {
            responseData = responseData.prefix(upTo: nlIndex)
        }
        guard !responseData.isEmpty else {
            return (nil, "Empty response from daemon", false)
        }

        do {
            let resp = try JSONDecoder().decode(IPCResponse.self, from: responseData)
            let err = resp.status == "ok" ? nil : (resp.message ?? "Daemon returned an error")
            return (resp, err, false)
        } catch {
            return (nil, "Invalid JSON response: \(error.localizedDescription)", false)
        }
    }

    public func getStatus(
        includeSensors: Bool = true,
        includeHistory: Bool = true,
        includeConflicts: Bool = true,
        fallbackHardware: HardwareBackend? = nil,
        fallbackHardwareProvider: (() -> HardwareBackend)? = nil
    ) -> StatusData {
        let payload: [String: Any] = [
            "action": "status",
            "include_sensors": includeSensors,
            "include_history": includeHistory,
            "include_conflicts": includeConflicts,
        ]
        if let resp = sendRequest(payload), resp.status == "ok", var data = resp.data {
            data.daemonConnected = true
            return data
        }

        let hw = fallbackHardware ?? fallbackHardwareProvider?() ?? AppleSMCBackend()
        let cfg = ConfigStore().config
        let engine = CurveEngine(
            customPoints: cfg.customCurve.compactMap { $0.count >= 2 ? CurvePoint(temp: $0[0], percent: $0[1]) : nil },
            hysteresisDeadband: cfg.tuning.hysteresisDeadband,
            stepDownRate: cfg.tuning.stepDownRate,
            smoothingWindowSec: cfg.tuning.smoothingWindowSec,
            criticalTemp: cfg.alerts.critTempThreshold
        )
        engine.setProfile(cfg.activeProfile)

        let temps = hw.getTemperatures(source: cfg.sensorSource, includeAllSensors: includeSensors)
        let fans = hw.getFanStatuses()
        let conflicts = includeConflicts ? hw.checkConflictingServices(force: false) : []
        let previewPct: Double? = (engine.activeProfile == "firmware")
            ? nil
            : (engine.previewPercent(temp: temps.controlTemp) * 10.0).rounded() / 10.0
        let previewRpm: Int?
        if let pct = previewPct, let first = fans.first {
            previewRpm = percentToRpm(pct, minRpm: first.minRpm, maxRpm: first.maxRpm)
        } else {
            previewRpm = nil
        }

        let powerSrc = (csmc_is_on_battery() == 1) ? "battery" : "ac"
        let lowPwr = ProcessInfo.processInfo.isLowPowerModeEnabled
        return StatusData(
            platform: hw.platformName,
            machineModel: hw.machineModel,
            daemonConnected: false,
            authorized: false,
            mode: engine.activeProfile == "firmware" ? "firmware" : "curve",
            powerSource: powerSrc,
            lowPowerMode: lowPwr,
            sleepState: "awake",
            power: PowerStatus(
                batteryAutoProfileEnabled: cfg.power.batteryAutoProfileEnabled,
                batteryProfile: cfg.power.batteryProfile,
                acProfile: cfg.activeProfile,
                autoProfileActive: false
            ),
            temperatures: temps,
            fans: fans,
            sensorSource: cfg.sensorSource,
            sensorSources: hw.getSensorSources(gpuTemps: temps.gpuTemps),
            curve: engine.snapshot(),
            calculatedTargetPct: previewPct,
            calculatedTargetRpm: previewRpm,
            manualOverrides: [:],
            conflicts: conflicts,
            canControl: false,
            alerts: cfg.alerts,
            activeAlerts: [],
            history: []
        )
    }

    public func getSummary(
        fallbackHardware: HardwareBackend? = nil,
        fallbackHardwareProvider: (() -> HardwareBackend)? = nil
    ) -> SummaryData {
        if let resp = sendRequest(["action": "summary"]) {
            if resp.status == "ok", var summary = resp.summary {
                summary.daemonConnected = true
                return summary
            }
            // Older daemons (e.g. v1.0.x) do not implement "summary" but support "status".
            if resp.status == "error",
               (resp.message ?? "").localizedCaseInsensitiveContains("unknown action"),
               let statusResp = sendRequest([
                   "action": "status",
                   "include_sensors": false,
                   "include_history": false,
                   "include_conflicts": false,
               ]),
               statusResp.status == "ok",
               let data = statusResp.data {
                return SummaryData(
                    daemonConnected: true,
                    authorized: data.authorized,
                    mode: data.mode,
                    activeProfile: data.curve.activeProfile,
                    powerSource: data.powerSource,
                    lowPowerMode: data.lowPowerMode,
                    sleepState: data.sleepState,
                    autoProfileActive: data.power.autoProfileActive,
                    controlTemp: data.temperatures.controlTemp,
                    cpuTemp: data.temperatures.cpuTemp,
                    gpuTemps: data.temperatures.gpuTemps,
                    fans: data.fans,
                    manualOverrides: data.manualOverrides,
                    activeAlerts: data.activeAlerts
                )
            }
        }

        let hw = fallbackHardware ?? fallbackHardwareProvider?() ?? AppleSMCBackend()
        let cfg = ConfigStore().config
        let temps = hw.getTemperatures(source: cfg.sensorSource, includeAllSensors: false)
        let fans = hw.getFanStatuses()
        let powerSrc = (csmc_is_on_battery() == 1) ? "battery" : "ac"
        return SummaryData(
            daemonConnected: false,
            authorized: false,
            mode: cfg.activeProfile == "firmware" ? "firmware" : "curve",
            activeProfile: cfg.activeProfile,
            powerSource: powerSrc,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            sleepState: "awake",
            autoProfileActive: false,
            controlTemp: temps.controlTemp,
            cpuTemp: temps.cpuTemp,
            gpuTemps: temps.gpuTemps,
            fans: fans,
            manualOverrides: [:],
            activeAlerts: []
        )
    }

    @discardableResult
    public func setPower(_ power: PowerConfig) -> Bool {
        let payload: [String: Any] = [
            "battery_auto_profile_enabled": power.batteryAutoProfileEnabled,
            "battery_profile": power.batteryProfile,
        ]
        return sendRequest(["action": "set_power", "power": payload])?.status == "ok"
    }

    @discardableResult
    public func setProfile(_ name: String) -> Bool {
        sendRequest(["action": "set_profile", "profile": name])?.status == "ok"
    }

    @discardableResult
    public func setSensorSource(_ source: String) -> Bool {
        sendRequest(["action": "set_sensor_source", "source": source])?.status == "ok"
    }

    @discardableResult
    public func setCustomCurve(_ points: [CurvePoint]) -> Bool {
        let raw = points.map { [$0.temp, $0.percent] }
        return sendRequest(["action": "set_custom_curve", "points": raw])?.status == "ok"
    }

    @discardableResult
    public func setTuning(_ tuning: TuningConfig) -> Bool {
        let payload: [String: Any] = [
            "hysteresis_deadband": tuning.hysteresisDeadband,
            "step_down_rate": tuning.stepDownRate,
            "smoothing_window_sec": tuning.smoothingWindowSec,
        ]
        return sendRequest(["action": "set_tuning", "tuning": payload])?.status == "ok"
    }

    @discardableResult
    public func setAlerts(_ alerts: AlertsConfig) -> Bool {
        let payload: [String: Any] = [
            "enabled": alerts.enabled,
            "crit_temp_threshold": alerts.critTempThreshold,
            "fan_stall_rpm": alerts.fanStallRpm,
        ]
        return sendRequest(["action": "set_alerts", "alerts": payload])?.status == "ok"
    }

    @discardableResult
    public func setManualPercent(fanId: String = "all", percent: Double) -> Bool {
        sendRequest(["action": "set_manual", "fan_id": fanId, "percent": percent])?.status == "ok"
    }

    @discardableResult
    public func setManualRpm(fanId: String = "all", rpm: Int) -> Bool {
        sendRequest(["action": "set_manual", "fan_id": fanId, "rpm": rpm])?.status == "ok"
    }

    @discardableResult
    public func resetAuto() -> Bool {
        sendRequest(["action": "reset_auto"])?.status == "ok"
    }
}
