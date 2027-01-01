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
    var failWrites: Bool = false
    var restoreCount: Int = 0
    var invalidateCount: Int = 0
    var reconnectCount: Int = 0
    var lastIncludeAllSensors: Bool?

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
        getTemperatures(source: source, includeAllSensors: true)
    }

    func getTemperatures(source: String, includeAllSensors: Bool) -> TemperatureReport {
        lastIncludeAllSensors = includeAllSensors
        let gpus = [GpuReading(id: "gpu1", name: "GPU 1 (TG0D)", temp: gpu1Temp)]
        let ctrl: Double
        switch source {
        case "cpu": ctrl = cpuTemp
        case "gpu1": ctrl = gpu1Temp
        case "average": ctrl = ((cpuTemp + gpu1Temp) / 2.0 * 10.0).rounded() / 10.0
        default: ctrl = max(cpuTemp, gpu1Temp)
        }
        let sensors = includeAllSensors
            ? [
                SensorReading(id: "TCXc", chip: "AppleSMC", label: "CPU PECI", temp: cpuTemp),
                SensorReading(id: "TG0D", chip: "AppleSMC", label: "GPU 1 Diode", temp: gpu1Temp),
            ]
            : []
        return TemperatureReport(
            controlTemp: ctrl,
            source: source,
            cpuTemp: cpuTemp,
            cpuLabel: "CPU PECI (TCXc)",
            cpuCores: [cpuTemp],
            gpuTemps: gpus,
            sensors: sensors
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
        if failWrites {
            return false
        }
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
        restoreCount += 1
    }

    func invalidateWriteCache() {
        invalidateCount += 1
    }

    func reconnectIfNeeded() {
        reconnectCount += 1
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
            try? daemon.run(enableSystemPowerMonitor: false)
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

        let summary = client.getSummary()
        XCTAssertTrue(summary.daemonConnected)
        XCTAssertEqual(summary.mode, "curve")

        let compactStatus = client.getStatus(includeSensors: false, includeHistory: false, includeConflicts: false)
        XCTAssertTrue(compactStatus.temperatures.sensors.isEmpty)
        XCTAssertTrue(compactStatus.history.isEmpty)
        XCTAssertTrue(compactStatus.conflicts.isEmpty)

        XCTAssertTrue(client.setManualPercent(fanId: "all", percent: 50.0))
        status = client.getStatus()
        XCTAssertEqual(status.mode, "manual")
        XCTAssertEqual(hw.targetRpm, 1345)

        XCTAssertTrue(client.resetAuto())
        status = client.getStatus()
        XCTAssertEqual(status.mode, "firmware")
        XCTAssertFalse(hw.manualMode)

        let beforeWrites = hw.writeCount
        let missingPath = tmpDir.appendingPathComponent("none.sock").path
        XCTAssertEqual(SocketPaths.candidateSockets(explicit: missingPath), [missingPath])
        let disconnectedClient = UnixIPCClient(socketPath: missingPath)
        let fallbackStatus = disconnectedClient.getStatus(fallbackHardware: hw)
        XCTAssertFalse(fallbackStatus.daemonConnected)
        XCTAssertEqual(hw.writeCount, beforeWrites)
    }

    func testSleepDarkWakePowerAutoProfileAndAdaptiveInterval() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sockPath = tmpDir.appendingPathComponent("daemon.sock").path
        let cfgPath = tmpDir.appendingPathComponent("config.json").path
        let hw = MockHardwareBackend()
        hw.cpuTemp = 50.0
        hw.gpu1Temp = 45.0

        let daemon = DaemonController(
            socketPath: sockPath,
            configPath: cfgPath,
            hardware: hw,
            initialPowerSource: "ac",
            initialLowPowerMode: false
        )

        // Initial AC balanced steady steps
        daemon.controlStep(now: 10.0)
        daemon.controlStep(now: 11.0)
        XCTAssertEqual(hw.lastIncludeAllSensors, false)
        XCTAssertTrue(hw.manualMode)
        XCTAssertEqual(daemon.computeControlInterval(now: 11.0), 1.5, accuracy: 0.01)

        // Enable battery auto-profile -> quiet
        let pwrResp = daemon.handleRequest(
            Data("{\"action\":\"set_power\",\"power\":{\"battery_auto_profile_enabled\":true,\"battery_profile\":\"quiet\"}}".utf8),
            authorized: true
        )
        let pwrDecoded = try JSONDecoder().decode(IPCResponse.self, from: pwrResp)
        XCTAssertEqual(pwrDecoded.status, "ok")

        // Transition AC -> Battery switches active profile to quiet while keeping ac_profile=balanced
        daemon.handlePowerSourceChanged(onBattery: true, lowPowerMode: false)
        daemon.controlStep(now: 12.0)
        XCTAssertEqual(daemon.curveEngine.activeProfile, "quiet")
        XCTAssertEqual(daemon.computeControlInterval(now: 12.0), 2.5, accuracy: 0.01)

        let stResp = daemon.handleRequest(Data("{\"action\":\"status\"}".utf8), authorized: true)
        let stDecoded = try JSONDecoder().decode(IPCResponse.self, from: stResp)
        XCTAssertEqual(stDecoded.data?.powerSource, "battery")
        XCTAssertEqual(stDecoded.data?.power.acProfile, "balanced")
        XCTAssertTrue(stDecoded.data?.power.autoProfileActive ?? false)

        // Transition Battery -> AC restores balanced
        daemon.handlePowerSourceChanged(onBattery: false, lowPowerMode: false)
        XCTAssertEqual(daemon.curveEngine.activeProfile, "balanced")

        // Sleep restores failsafe and pauses control steps
        let writesBeforeSleep = hw.writeCount
        daemon.handleSystemWillSleep()
        XCTAssertFalse(hw.manualMode)
        XCTAssertEqual(hw.restoreCount, 1)
        XCTAssertEqual(hw.invalidateCount, 1)
        XCTAssertEqual(daemon.computeControlInterval(now: 15.0), 30.0, accuracy: 0.01)

        daemon.controlStep(now: 16.0)
        XCTAssertEqual(hw.writeCount, writesBeforeSleep)

        // Dark Wake stays in firmware auto (unless critical temp)
        daemon.handleSystemDidWake(isDarkWake: true, onBattery: true, lowPowerMode: false)
        XCTAssertEqual(hw.reconnectCount, 1)
        XCTAssertEqual(daemon.computeControlInterval(now: 20.0), 5.0, accuracy: 0.01)
        daemon.controlStep(now: 20.0)
        XCTAssertFalse(hw.manualMode)

        // Dark Wake emergency override triggers at >= critTempThreshold
        hw.cpuTemp = 90.0
        daemon.controlStep(now: 25.0)
        XCTAssertTrue(daemon.curveEngine.emergencyActive)
        XCTAssertTrue(hw.manualMode)
        XCTAssertEqual(hw.targetRpm, 1900)
        XCTAssertEqual(daemon.computeControlInterval(now: 25.0), 1.0, accuracy: 0.01)

        // Display Wake returns to normal curve
        hw.cpuTemp = 50.0
        daemon.handleDisplayDidWake()
        daemon.controlStep(now: 30.0)
        XCTAssertFalse(daemon.curveEngine.emergencyActive)
        XCTAssertTrue(hw.manualMode)
    }

    func testFanStallAlertRequiresConsecutiveSamplesAndResetsOnRecovery() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sockPath = tmpDir.appendingPathComponent("daemon.sock").path
        let cfgPath = tmpDir.appendingPathComponent("config.json").path
        let hw = MockHardwareBackend()
        hw.cpuTemp = 55.0
        hw.gpu1Temp = 50.0
        let daemon = DaemonController(socketPath: sockPath, configPath: cfgPath, hardware: hw)

        func activeAlertTypes() throws -> [String] {
            let raw = daemon.handleRequest(Data("{\"action\":\"summary\"}".utf8), authorized: true)
            let decoded = try JSONDecoder().decode(IPCResponse.self, from: raw)
            return decoded.summary?.activeAlerts.map(\.type) ?? []
        }

        // Transient 0 RPM glitches below 3 consecutive samples must not alert.
        hw.currentRpm = 0
        daemon.controlStep(now: 100.0)
        XCTAssertEqual(try activeAlertTypes(), [])
        daemon.controlStep(now: 101.0)
        XCTAssertEqual(try activeAlertTypes(), [])

        // Recovery resets the streak.
        hw.currentRpm = 1200
        daemon.controlStep(now: 102.0)
        XCTAssertEqual(try activeAlertTypes(), [])

        hw.currentRpm = 0
        daemon.controlStep(now: 103.0)
        XCTAssertEqual(try activeAlertTypes(), [])
        daemon.controlStep(now: 104.0)
        XCTAssertEqual(try activeAlertTypes(), [])

        // Third consecutive stalled sample raises the alert.
        daemon.controlStep(now: 105.0)
        XCTAssertEqual(try activeAlertTypes(), ["fan_stall"])

        // Recovery clears the alert immediately.
        hw.currentRpm = 1250
        daemon.controlStep(now: 106.0)
        XCTAssertEqual(try activeAlertTypes(), [])

        // Sleep/wake resets partial streaks.
        hw.currentRpm = 0
        daemon.controlStep(now: 107.0)
        daemon.controlStep(now: 108.0)
        daemon.handleSystemWillSleep()
        daemon.handleSystemDidWake(isDarkWake: false)
        daemon.controlStep(now: 110.0)
        XCTAssertEqual(try activeAlertTypes(), [])
    }

    func testUpdaterParsingVerificationAndPreferences() throws {
        XCTAssertEqual(SemanticVersion("v1.2.3")?.description, "1.2.3")
        XCTAssertTrue(SemanticVersion("v1.0.1")! > SemanticVersion("1.0.0")!)
        XCTAssertNil(SemanticVersion("v1.2.0-rc1"))

        XCTAssertTrue(UpdateVerifier.isAllowedURL(URL(string: "https://api.github.com/repos/cook0001/ThermalCtl/releases/latest")!))
        XCTAssertTrue(UpdateVerifier.isAllowedURL(URL(string: "https://objects.githubusercontent.com/release/pkg")!))
        XCTAssertFalse(UpdateVerifier.isAllowedURL(URL(string: "http://github.com/cook0001/ThermalCtl")!))
        XCTAssertFalse(UpdateVerifier.isAllowedURL(URL(string: "https://evil.example.com/pkg")!))

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sampleFile = tmpDir.appendingPathComponent("ThermalCtl-1.1.0-mac-universal.pkg")
        try Data("sample-pkg-payload".utf8).write(to: sampleFile)
        let digest = try UpdateVerifier.sha256Hex(fileURL: sampleFile)
        let sums = UpdateVerifier.parseSHA256Sums("\(digest)  ThermalCtl-1.1.0-mac-universal.pkg\n")
        XCTAssertEqual(sums["ThermalCtl-1.1.0-mac-universal.pkg"], digest)

        let releaseJSON = """
        {
          "tag_name": "v1.1.0",
          "draft": false,
          "prerelease": false,
          "html_url": "https://github.com/cook0001/ThermalCtl/releases/tag/v1.1.0",
          "body": "Bug fixes and battery improvements.",
          "assets": [
            {
              "name": "ThermalCtl-1.1.0-mac-universal.pkg",
              "browser_download_url": "https://github.com/cook0001/ThermalCtl/releases/download/v1.1.0/ThermalCtl-1.1.0-mac-universal.pkg"
            },
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://github.com/cook0001/ThermalCtl/releases/download/v1.1.0/SHA256SUMS.txt"
            }
          ]
        }
        """
        let resNew = GitHubUpdateClient.parseLatestReleaseJSON(Data(releaseJSON.utf8), currentVersion: "1.0.0")
        if case .updateAvailable(let rel) = resNew {
            XCTAssertEqual(rel.version, "1.1.0")
            XCTAssertEqual(rel.pkgAssetName, "ThermalCtl-1.1.0-mac-universal.pkg")
            XCTAssertNotNil(rel.checksumsURL)
        } else {
            XCTFail("Expected updateAvailable, got \(resNew)")
        }

        let resSame = GitHubUpdateClient.parseLatestReleaseJSON(Data(releaseJSON.utf8), currentVersion: "1.1.0")
        XCTAssertEqual(resSame, .upToDate(currentVersion: "1.1.0"))

        let preJSON = """
        {
          "tag_name": "v2.0.0",
          "draft": false,
          "prerelease": true,
          "html_url": "https://github.com/cook0001/ThermalCtl/releases/tag/v2.0.0",
          "assets": []
        }
        """
        XCTAssertEqual(
            GitHubUpdateClient.parseLatestReleaseJSON(Data(preJSON.utf8), currentVersion: "1.0.0"),
            .upToDate(currentVersion: "1.0.0")
        )

        let suite = "com.cook0001.thermalctl.tests.\(UUID().uuidString)"
        let prefs = UpdatePreferences(suiteName: suite)
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        XCTAssertFalse(prefs.autoCheckEnabled)
        XCTAssertFalse(prefs.shouldRunAutoCheck())
        prefs.autoCheckEnabled = true
        XCTAssertTrue(prefs.shouldRunAutoCheck(now: Date(timeIntervalSince1970: 1000)))
        prefs.lastCheckedAt = Date(timeIntervalSince1970: 1000)
        XCTAssertFalse(prefs.shouldRunAutoCheck(now: Date(timeIntervalSince1970: 1000 + 3600)))
        XCTAssertTrue(prefs.shouldRunAutoCheck(now: Date(timeIntervalSince1970: 1000 + 90000)))
    }

    func testDarkWakeModeReportingAndUserPromotion() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sockPath = tmpDir.appendingPathComponent("daemon.sock").path
        let cfgPath = tmpDir.appendingPathComponent("config.json").path
        let hw = MockHardwareBackend()
        hw.cpuTemp = 50.0
        hw.gpu1Temp = 45.0

        let daemon = DaemonController(
            socketPath: sockPath,
            configPath: cfgPath,
            hardware: hw,
            initialPowerSource: "ac",
            initialLowPowerMode: false
        )

        daemon.handleSystemDidWake(isDarkWake: true, onBattery: false, lowPowerMode: false)
        daemon.controlStep(now: 10.0)
        let darkStatusRaw = daemon.handleRequest(Data("{\"action\":\"status\"}".utf8), authorized: true)
        let darkStatus = try JSONDecoder().decode(IPCResponse.self, from: darkStatusRaw)
        XCTAssertEqual(darkStatus.data?.sleepState, "dark_wake")
        XCTAssertEqual(darkStatus.data?.mode, "firmware")
        XCTAssertFalse(hw.manualMode)

        // Explicit user control command promotes dark_wake -> awake and applies manual override.
        let manualRaw = daemon.handleRequest(
            Data("{\"action\":\"set_manual\",\"fan_id\":\"all\",\"percent\":65}".utf8),
            authorized: true
        )
        let manualResp = try JSONDecoder().decode(IPCResponse.self, from: manualRaw)
        XCTAssertEqual(manualResp.status, "ok")
        XCTAssertEqual(manualResp.mode, "manual")
        XCTAssertTrue(hw.manualMode)
        XCTAssertEqual(hw.targetRpm, percentToRpm(65.0, minRpm: 790, maxRpm: 1900))

        let awakeStatusRaw = daemon.handleRequest(Data("{\"action\":\"status\"}".utf8), authorized: true)
        let awakeStatus = try JSONDecoder().decode(IPCResponse.self, from: awakeStatusRaw)
        XCTAssertEqual(awakeStatus.data?.sleepState, "awake")
        XCTAssertEqual(awakeStatus.data?.history.last?.targetPct, 65.0)
    }

    func testHistoryDeduplicatesSameSecondAndHandlesWriteFailure() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sockPath = tmpDir.appendingPathComponent("daemon.sock").path
        let cfgPath = tmpDir.appendingPathComponent("config.json").path
        let hw = MockHardwareBackend()
        let daemon = DaemonController(socketPath: sockPath, configPath: cfgPath, hardware: hw)

        daemon.controlStep(now: 50.0)
        daemon.controlStep(now: 50.1)
        let histRaw = daemon.handleRequest(Data("{\"action\":\"get_history\"}".utf8), authorized: true)
        let hist = try JSONDecoder().decode(IPCResponse.self, from: histRaw).history ?? []
        let timestamps = hist.map(\.t)
        XCTAssertEqual(timestamps.count, Set(timestamps).count)

        hw.failWrites = true
        hw.currentRpm = 0
        daemon.controlStep(now: 51.0)
        daemon.controlStep(now: 52.0)
        daemon.controlStep(now: 53.0)
        let sumRaw = daemon.handleRequest(Data("{\"action\":\"summary\"}".utf8), authorized: true)
        let sum = try JSONDecoder().decode(IPCResponse.self, from: sumRaw).summary
        XCTAssertEqual(sum?.daemonConnected, true)
    }

    func testSlowClientDoesNotBlockOtherIPCClients() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sockPath = tmpDir.appendingPathComponent("daemon.sock").path
        let cfgPath = tmpDir.appendingPathComponent("config.json").path
        let hw = MockHardwareBackend()
        let daemon = DaemonController(socketPath: sockPath, configPath: cfgPath, hardware: hw)

        let thread = Thread {
            try? daemon.run(enableSystemPowerMonitor: false)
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

        // Open a slow-loris socket that sends 1 partial byte without newline and stalls.
        let slowFD = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(slowFD, 0)
        defer { if slowFD >= 0 { close(slowFD) } }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(sockPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            rawBuf.copyBytes(from: pathBytes)
            rawBuf[pathBytes.count] = 0
        }
        let connRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                connect(slowFD, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(connRes, 0)
        var partialByte: UInt8 = 0x7B // '{'
        _ = Darwin.write(slowFD, &partialByte, 1)

        // Another client must still receive a prompt response without waiting on the slow client.
        let start = ProcessInfo.processInfo.systemUptime
        let client = UnixIPCClient(socketPath: sockPath)
        let summary = client.getSummary()
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        XCTAssertTrue(summary.daemonConnected)
        XCTAssertLessThan(elapsed, 0.75)
    }

    func testLegacyDaemonSummaryFallsBackToStatusWithoutConstructingHardware() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sockPath = tmpDir.appendingPathComponent("legacy.sock").path
        let cfgPath = tmpDir.appendingPathComponent("config.json").path
        let hw = MockHardwareBackend()
        let helperDaemon = DaemonController(socketPath: sockPath + ".unused", configPath: cfgPath, hardware: hw)
        helperDaemon.controlStep(now: 1.0)
        let statusResponseBytes = helperDaemon.handleRequest(
            Data("{\"action\":\"status\",\"include_sensors\":false,\"include_history\":false,\"include_conflicts\":false}".utf8),
            authorized: true
        )

        let serverFD = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(serverFD, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(sockPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            rawBuf.copyBytes(from: pathBytes)
            rawBuf[pathBytes.count] = 0
        }
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(serverFD, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bindRes, 0)
        XCTAssertEqual(Darwin.listen(serverFD, 8), 0)
        defer {
            close(serverFD)
            unlink(sockPath)
        }

        let serverDone = expectation(description: "legacy server handled summary + status")
        DispatchQueue.global().async {
            for _ in 0..<2 {
                let cfd = accept(serverFD, nil, nil)
                if cfd < 0 { break }
                var buf = [UInt8](repeating: 0, count: 4096)
                let n = Darwin.read(cfd, &buf, buf.count)
                let reqStr = n > 0 ? String(bytes: buf[0..<n], encoding: .utf8) ?? "" : ""
                var reply: Data
                if reqStr.contains("\"summary\"") {
                    reply = Data("{\"status\":\"error\",\"message\":\"Unknown action: summary\"}\n".utf8)
                } else {
                    reply = statusResponseBytes + Data([0x0A])
                }
                reply.withUnsafeBytes { ptr in
                    if let base = ptr.baseAddress {
                        _ = Darwin.write(cfd, base, reply.count)
                    }
                }
                close(cfd)
            }
            serverDone.fulfill()
        }

        var providerCalls = 0
        let client = UnixIPCClient(socketPath: sockPath)
        let summary = client.getSummary(fallbackHardwareProvider: {
            providerCalls += 1
            return hw
        })
        wait(for: [serverDone], timeout: 2.0)

        XCTAssertTrue(summary.daemonConnected)
        XCTAssertTrue(summary.authorized)
        XCTAssertEqual(summary.mode, "curve")
        XCTAssertEqual(providerCalls, 0)

        // When socket is missing, lazy provider is invoked once per call instead of constructing AppleSMCBackend.
        let missingClient = UnixIPCClient(socketPath: tmpDir.appendingPathComponent("missing.sock").path)
        let fallbackSummary = missingClient.getSummary(fallbackHardwareProvider: {
            providerCalls += 1
            return hw
        })
        XCTAssertFalse(fallbackSummary.daemonConnected)
        XCTAssertEqual(providerCalls, 1)
    }
}
