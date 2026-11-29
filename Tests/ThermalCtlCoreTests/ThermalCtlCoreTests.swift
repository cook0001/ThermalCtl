import Foundation
import ThermalCtlCore
import XCTest

private final class MockHardwareBackend: HardwareBackend {
    let platformName = "macos"
    let machineModel = "Apple MacPro6,1"
    var fanDescriptors: [FanDescriptor] = [
        FanDescriptor(
            id: "smc_fan0",
            index: 0,
            label: "Main",
            driver: "applesmc",
            minRpm: 790,
            maxRpm: 1900,
            canWrite: true
        )
    ]

    var currentRpm: Int = 1100
    var targetRpm: Int = 1100
    var manualMode: Bool = false
    var cpuTemp: Double = 60.0
    var gpu1Temp: Double = 52.0
    var writeCount: Int = 0

    func getFanStatuses() -> [FanStatus] {
        let pct = (rpmToPercent(Double(currentRpm), minRpm: 790, maxRpm: 1900) * 10.0).rounded() / 10.0
        return [
            FanStatus(
                id: "smc_fan0",
                label: "Main",
                driver: "applesmc",
                currentRpm: currentRpm,
                targetRpm: targetRpm,
                minRpm: 790,
                maxRpm: 1900,
                percent: pct,
                manualMode: manualMode,
                canWrite: true
            )
        ]
    }

    func getTemperatures(source: String) -> TemperatureReport {
        let gpus = [GpuReading(id: "gpu1", name: "GPU 1 (TG0D)", temp: gpu1Temp)]
        let ctrl: Double
        switch source {
        case "cpu": ctrl = cpuTemp
        case "gpu1": ctrl = gpu1Temp
        case "average": ctrl = ((cpuTemp + gpu1Temp) / 2.0 * 10.0).rounded() / 10.0
        default: ctrl = max(cpuTemp, gpu1Temp)
        }
        return TemperatureReport(
            controlTemp: ctrl,
            source: source,
            cpuTemp: cpuTemp,
            cpuLabel: "CPU PECI (TCXc)",
            cpuCores: [cpuTemp],
            gpuTemps: gpus,
            sensors: [
                SensorReading(id: "TCXc", chip: "AppleSMC", label: "CPU PECI", temp: cpuTemp),
                SensorReading(id: "TG0D", chip: "AppleSMC", label: "GPU 1 Diode", temp: gpu1Temp),
            ]
        )
    }

    func getSensorSources(gpuTemps: [GpuReading]) -> [SensorSourceOption] {
        [
            SensorSourceOption(id: "max", name: "Peak Component", desc: "Highest"),
            SensorSourceOption(id: "cpu", name: "CPU Only", desc: "CPU"),
        ]
    }

    @discardableResult
    func setFanPercent(fanId: String, percent: Double) -> Bool {
        writeCount += 1
        manualMode = true
        targetRpm = percentToRpm(percent, minRpm: 790, maxRpm: 1900)
        return true
    }

    @discardableResult
    func setFanRpm(fanId: String, rpm: Int) -> Bool {
        writeCount += 1
        manualMode = true
        targetRpm = Int(clamp(Double(rpm), min: 790, max: 1900))
        return true
    }

    @discardableResult
    func setFanFirmwareAuto(fanId: String) -> Bool {
        manualMode = false
        return true
    }

    func restoreFailsafe() {
        manualMode = false
    }

    func checkConflictingServices(force: Bool) -> [String] {
        []
    }
}

final class ThermalCtlCoreTests: XCTestCase {
    private struct FixtureFile: Decodable {
        let cases: [FixtureCase]
    }

    private struct FixtureCase: Decodable {
        let name: String
        let profile: String
        let custom_points: [[Double]]?
        let tuning: FixtureTuning
        let steps: [FixtureStep]
    }

    private struct FixtureTuning: Decodable {
        let hysteresis_deadband: Double
        let step_down_rate: Double
        let smoothing_window_sec: Int
        let critical_temp: Double
    }

    private struct FixtureStep: Decodable {
        let t: Double
        let temp: Double
        let expected_pct: Double?
    }

    func testCurveVectors() throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        let testsDir = thisFile.deletingLastPathComponent().deletingLastPathComponent()
        let fixtureURL = testsDir.appendingPathComponent("Fixtures/curve_vectors.json")
        let data = try Data(contentsOf: fixtureURL)
        let fixtures = try JSONDecoder().decode(FixtureFile.self, from: data)

        for testCase in fixtures.cases {
            let customPts = testCase.custom_points?.map { CurvePoint(temp: $0[0], percent: $0[1]) }
            let engine = CurveEngine(
                customPoints: customPts,
                hysteresisDeadband: testCase.tuning.hysteresis_deadband,
                stepDownRate: testCase.tuning.step_down_rate,
                smoothingWindowSec: testCase.tuning.smoothing_window_sec,
                criticalTemp: testCase.tuning.critical_temp
            )
            XCTAssertTrue(engine.setProfile(testCase.profile), "Failed profile \(testCase.profile)")

            for step in testCase.steps {
                let got = engine.evaluate(currentTemp: step.temp, now: step.t)
                if let expected = step.expected_pct {
                    XCTAssertNotNil(got, "Case \(testCase.name) at t=\(step.t)")
                    XCTAssertEqual(got ?? -1, expected, accuracy: 0.01, "Case \(testCase.name) at t=\(step.t)")
                } else {
                    XCTAssertNil(got, "Case \(testCase.name) at t=\(step.t) expected nil")
                }
            }
        }
    }

    func testSMCCodecsIntelAndAppleSilicon() {
        let fpe2 = SMCCodec.encodeFPE2(1345.0)
        XCTAssertEqual(fpe2.count, 2)
        XCTAssertEqual(SMCCodec.decodeFPE2(fpe2) ?? -1, 1345.0, accuracy: 0.25)

        let flt = SMCCodec.encodeFloat(2450.5)
        XCTAssertEqual(flt.count, 4)
        XCTAssertEqual(SMCCodec.decodeFloat(flt) ?? -1, 2450.5, accuracy: 0.01)

        XCTAssertEqual(SMCCodec.decodeSP78([0x36, 0x80]) ?? -1, 54.5, accuracy: 0.01)
        XCTAssertEqual(SMCCodec.decodeSP78([0xD0, 0x00]) ?? 0, -48.0, accuracy: 0.01)

        let fdsBytes: [UInt8] = [0x00, 0x00, 0x10, 0x00, 0x4D, 0x61, 0x69, 0x6E, 0x20, 0x00]
        XCTAssertEqual(SMCCodec.decodeFanID(fdsBytes), "Main")
    }

    func testLegacyConfigMigrationAndPermissions() throws {
        let legacyJSON = """
        {
          "active_profile": "custom",
          "tuning": { "hysteresis_deadband": 2.5, "step_down_rate": 30, "smoothing_window_sec": 3 },
          "custom_curve": [[40.0, 790], [65.0, 1345], [82.0, 1900]]
        }
        """
        let (cfg, migrated) = ConfigStore.migrateRawJSON(Data(legacyJSON.utf8), minRpm: 790, maxRpm: 1900)
        XCTAssertTrue(migrated)
        XCTAssertEqual(cfg.version, 2)
        XCTAssertEqual(cfg.customCurve[0], [40.0, 0.0])
        XCTAssertEqual(cfg.customCurve[1], [65.0, 50.0])
        XCTAssertEqual(cfg.customCurve[2], [82.0, 100.0])
        XCTAssertLessThanOrEqual(cfg.tuning.stepDownRate, 25.0)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let cfgPath = tmpDir.appendingPathComponent("config.json").path
        let store = ConfigStore(configPath: cfgPath)
        XCTAssertTrue(store.save(cfg))
        let attrs = try FileManager.default.attributesOfItem(atPath: cfgPath)
        let posix = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(posix, 0o644)
    }

    func testDaemonSocketIPCAuthAndFirmwareAuto() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sockPath = tmpDir.appendingPathComponent("daemon.sock").path
        let cfgPath = tmpDir.appendingPathComponent("config.json").path
        let hw = MockHardwareBackend()
        let daemon = DaemonController(socketPath: sockPath, configPath: cfgPath, hardware: hw)

        let readRespData = daemon.handleRequest(Data("{\"action\":\"status\"}".utf8), authorized: false)
        let readResp = try JSONDecoder().decode(IPCResponse.self, from: readRespData)
        XCTAssertEqual(readResp.status, "ok")
        XCTAssertEqual(readResp.data?.authorized, false)

        let denyRespData = daemon.handleRequest(
            Data("{\"action\":\"set_profile\",\"profile\":\"maximum\"}".utf8),
            authorized: false
        )
        let denyResp = try JSONDecoder().decode(IPCResponse.self, from: denyRespData)
        XCTAssertEqual(denyResp.status, "error")
        XCTAssertEqual(denyResp.code, "unauthorized")

        let thread = Thread {
            try? daemon.run()
        }
        thread.start()
        for _ in 0..<40 {
            if FileManager.default.fileExists(atPath: sockPath) { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        defer {
            daemon.requestStop()
            Thread.sleep(forTimeInterval: 0.25)
        }

        let client = UnixIPCClient(socketPath: sockPath)
        var status = client.getStatus()
        XCTAssertTrue(status.daemonConnected)
        XCTAssertTrue(status.authorized)
        XCTAssertEqual(status.mode, "curve")

        XCTAssertTrue(client.setManualPercent(fanId: "all", percent: 50.0))
        status = client.getStatus()
        XCTAssertEqual(status.mode, "manual")
        XCTAssertEqual(hw.targetRpm, 1345)

        XCTAssertTrue(client.resetAuto())
        status = client.getStatus()
        XCTAssertEqual(status.mode, "firmware")
        XCTAssertFalse(hw.manualMode)

        let beforeWrites = hw.writeCount
        let disconnectedClient = UnixIPCClient(socketPath: tmpDir.appendingPathComponent("none.sock").path)
        let fallbackStatus = disconnectedClient.getStatus(fallbackHardware: hw)
        XCTAssertFalse(fallbackStatus.daemonConnected)
        XCTAssertEqual(hw.writeCount, beforeWrites)
    }
}
