import Darwin
import Foundation

public final class DaemonController {
    private static let readOnlyActions: Set<String> = ["status", "get_history"]
    private static let maxRequestBytes = 65536

    public let hardware: HardwareBackend
    public let configStore: ConfigStore
    public let curveEngine: CurveEngine
    public let socketPath: String

    private var sensorSource: String
    private var manualOverride: [String: Double] = [:]
    private var alertsConfig: AlertsConfig
    private var activeAlerts: [AlertItem] = []
    private var history: [HistorySample] = []
    private var lastFanTargetsRpm: [String: Int] = [:]
    private var lastCritLogTime: Double = 0
    private var lastStallLogTime: Double = 0

    private let lock = NSLock()
    private var serverFD: Int32 = -1
    private var running = false
    private let daemonUID = geteuid()

    public init(
        socketPath: String? = nil,
        configPath: String? = nil,
        hardware: HardwareBackend? = nil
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
        self.socketPath = socketPath ?? SocketPaths.defaultDaemonSocketPath()
    }

    private func currentModeLocked() -> String {
        if curveEngine.emergencyActive { return "emergency" }
        if !manualOverride.isEmpty { return "manual" }
        if curveEngine.activeProfile == "firmware" { return "firmware" }
        return "curve"
    }

    public func controlStep(now: Double = ProcessInfo.processInfo.systemUptime) {
        lock.lock()
        defer { lock.unlock() }
        controlStepLocked(now: now)
    }

    private func controlStepLocked(now: Double) {
        let temps = hardware.getTemperatures(source: sensorSource)
        let controlTemp = temps.controlTemp
        let curvePct = curveEngine.evaluate(currentTemp: controlTemp, now: now)
        lastFanTargetsRpm = [:]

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

        let fans = hardware.getFanStatuses()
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
        }

        activeAlerts = nextAlerts
    }

    private func buildStatusLocked(authorized: Bool) -> StatusData {
        let temps = hardware.getTemperatures(source: sensorSource)
        let fans = hardware.getFanStatuses()
        let conflicts = hardware.checkConflictingServices(force: false)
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
            history: history
        )
    }

    public func handleRequest(_ rawJSON: Data, authorized: Bool) -> Data {
        let encoder = JSONEncoder()

        func errorJSON(_ message: String, code: String? = nil) -> Data {
            let resp = IPCResponse(status: "error", code: code, message: message)
            return (try? encoder.encode(resp)) ?? Data("{\"status\":\"error\"}".utf8)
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
            let resp = IPCResponse(status: "ok", data: buildStatusLocked(authorized: authorized))
            return (try? encoder.encode(resp)) ?? errorJSON("Failed to encode status")

        case "get_history":
            let resp = IPCResponse(status: "ok", history: history)
            return (try? encoder.encode(resp)) ?? errorJSON("Failed to encode history")

        case "set_profile":
            guard let profile = obj["profile"] as? String, curveEngine.setProfile(profile) else {
                return errorJSON("Invalid profile")
            }
            manualOverride.removeAll()
            var cfg = configStore.config
            cfg.activeProfile = profile
            configStore.save(cfg)
            controlStepLocked(now: ProcessInfo.processInfo.systemUptime)
            let resp = IPCResponse(status: "ok", activeProfile: profile, mode: currentModeLocked())
            return (try? encoder.encode(resp)) ?? errorJSON("Encode error")

        case "set_sensor_source":
            guard let source = obj["source"] as? String, !source.isEmpty else {
                return errorJSON("Invalid sensor source")
            }
            sensorSource = source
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
            cfg.activeProfile = "custom"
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
            cfg.activeProfile = "firmware"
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

    public func run() throws {
        running = true
        defer { stop() }
        try setupSocket()

        fputs("[thermalctld] Active on \(socketPath) (profile=\(curveEngine.activeProfile))\n", stdout)
        fflush(stdout)

        var lastControlTime: Double = 0
        while running {
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastControlTime >= 1.0 {
                controlStep(now: now)
                lastControlTime = now
            }

            var pfd = pollfd(fd: serverFD, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, 200)
            if ready > 0 && (pfd.revents & Int16(POLLIN)) != 0 {
                let clientFD = accept(serverFD, nil, nil)
                if clientFD >= 0 {
                    serveClient(clientFD)
                }
            }
        }
    }

    public func requestStop() {
        running = false
    }

    public func stop() {
        running = false
        hardware.restoreFailsafe()
        if serverFD >= 0 {
            close(serverFD)
            serverFD = -1
        }
        if FileManager.default.fileExists(atPath: socketPath) {
            unlink(socketPath)
        }
    }
}
