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
import Foundation

public protocol HardwareBackend: AnyObject {
    var platformName: String { get }
    var machineModel: String { get }
    var fanDescriptors: [FanDescriptor] { get }

    func getFanStatuses() -> [FanStatus]
    func getTemperatures(source: String) -> TemperatureReport
    func getTemperatures(source: String, includeAllSensors: Bool) -> TemperatureReport
    func getSensorSources(gpuTemps: [GpuReading]) -> [SensorSourceOption]
    @discardableResult func setFanPercent(fanId: String, percent: Double) -> Bool
    @discardableResult func setFanRpm(fanId: String, rpm: Int) -> Bool
    @discardableResult func setFanFirmwareAuto(fanId: String) -> Bool
    func restoreFailsafe()
    func invalidateWriteCache()
    func reconnectIfNeeded()
    func checkConflictingServices(force: Bool) -> [String]
}

public extension HardwareBackend {
    func getTemperatures(source: String, includeAllSensors: Bool) -> TemperatureReport {
        getTemperatures(source: source)
    }

    func invalidateWriteCache() {}

    func reconnectIfNeeded() {}
}

public struct FanDescriptor: Equatable {
    public let id: String
    public let index: Int
    public let label: String
    public let driver: String
    public let minRpm: Int
    public let maxRpm: Int
    public let canWrite: Bool
    public let usesModeKey: Bool
    public let usesFloatRpm: Bool

    public init(
        id: String,
        index: Int,
        label: String,
        driver: String,
        minRpm: Int,
        maxRpm: Int,
        canWrite: Bool,
        usesModeKey: Bool = false,
        usesFloatRpm: Bool = false
    ) {
        self.id = id
        self.index = index
        self.label = label
        self.driver = driver
        self.minRpm = minRpm
        self.maxRpm = maxRpm
        self.canWrite = canWrite
        self.usesModeKey = usesModeKey
        self.usesFloatRpm = usesFloatRpm
    }
}

public enum SMCCodec {
    public static func fourCC(_ s: String) -> UInt32 {
        var result: UInt32 = 0
        for b in s.utf8.prefix(4) {
            result = (result << 8) | UInt32(b)
        }
        return result
    }

    public static func fourCCString(_ value: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }

    public static func decodeFPE2(_ bytes: [UInt8]) -> Double? {
        guard bytes.count >= 2 else { return nil }
        let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
        return Double(raw) / 4.0
    }

    public static func encodeFPE2(_ rpm: Double) -> [UInt8] {
        let clamped = clamp(rpm, min: 0.0, max: 16383.75)
        let raw = UInt16((clamped * 4.0).rounded())
        return [UInt8((raw >> 8) & 0xFF), UInt8(raw & 0xFF)]
    }

    public static func decodeFloat(_ bytes: [UInt8]) -> Double? {
        guard bytes.count >= 4 else { return nil }
        let bits =
            UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
        let val = Float(bitPattern: bits)
        guard val.isFinite else { return nil }
        return Double(val)
    }

    public static func encodeFloat(_ rpm: Double) -> [UInt8] {
        let bits = Float(clamp(rpm, min: 0.0, max: 20000.0)).bitPattern
        return [
            UInt8(bits & 0xFF),
            UInt8((bits >> 8) & 0xFF),
            UInt8((bits >> 16) & 0xFF),
            UInt8((bits >> 24) & 0xFF),
        ]
    }

    public static func decodeSP78(_ bytes: [UInt8]) -> Double? {
        guard bytes.count >= 2 else { return nil }
        let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
        return Double(raw) / 256.0
    }

    public static func decodeUInt16(_ bytes: [UInt8]) -> UInt16? {
        guard bytes.count >= 2 else { return nil }
        return (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
    }

    public static func encodeUInt16(_ value: UInt16) -> [UInt8] {
        [UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }

    public static func decodeUInt32(_ bytes: [UInt8]) -> UInt32? {
        guard bytes.count >= 4 else { return nil }
        return (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
    }

    public static func decodeFanID(_ bytes: [UInt8]) -> String? {
        guard bytes.count >= 6 else { return nil }
        let nameSlice = bytes[4..<min(bytes.count, 16)].prefix { $0 != 0 }
        let raw = String(bytes: nameSlice, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }
}

public final class AppleSMCBackend: HardwareBackend, @unchecked Sendable {
    public let platformName = "macos"
    public let machineModel: String
    public private(set) var fanDescriptors: [FanDescriptor] = []

    private var conn: io_connect_t = 0
    private var discoveredTempKeys: [(key: String, label: String)] = []
    private var controlTempKeys: [(key: String, label: String)] = []
    private var keyInfoCache: [UInt32: SMCKeyData_keyInfo_t] = [:]
    private var lastFanWrite: [String: (manual: Bool, targetRpm: Int?, writtenAt: Double)] = [:]
    private var lastReconnectAttemptAt: Double = 0
    private var conflictsCache: [String] = []
    private var conflictsCheckedAt: Double = 0
    private let lock = NSLock()

    private static let writeVerifyIntervalSec: Double = 15.0
    private static let reconnectThrottleSec: Double = 5.0
    private static let conflictsCacheTTL: Double = 60.0

    private static let excludedTempKeys: Set<String> = [
        "TC0E", "TC0F", "TC0J", "TC0T", "TCXR", "TCXr",
        "TG0J", "TG0T", "TG1J", "TG1T",
        "TH0F", "TH0R", "TFPR",
    ]

    private static let knownSensorLabels: [String: String] = [
        "TCXc": "CPU PECI",
        "TC0D": "CPU Die",
        "TC0P": "CPU Proximity",
        "TC1P": "CPU Proximity 2",
        "TC0c": "CPU Core 1",
        "TC1c": "CPU Core 2",
        "TC2c": "CPU Core 3",
        "TC3c": "CPU Core 4",
        "TC4c": "CPU Core 5",
        "TC5c": "CPU Core 6",
        "TC6c": "CPU Core 7",
        "TC7c": "CPU Core 8",
        "TCSc": "CPU System Agent",
        "TG0D": "GPU 1 Diode",
        "TG0P": "GPU 1 Proximity",
        "TG0M": "GPU 1 Memory",
        "TG0R": "GPU 1 VRM",
        "TG1D": "GPU 2 Diode",
        "TG1P": "GPU 2 Proximity",
        "TG1M": "GPU 2 Memory",
        "TG1R": "GPU 2 VRM",
        "TA0P": "Ambient 1",
        "TA1P": "Ambient 2",
        "TA2P": "Ambient 3",
        "TPCD": "Platform Controller Hub",
        "Te0T": "PCIe / Exhaust",
        "Tp0T": "Power Supply",
        "Tp0F": "Power Supply Secondary",
        "TM0P": "Memory Bank 1",
        "TM1P": "Memory Bank 2",
        "TMXP": "Memory Proximity",
        "TH0A": "Storage Diode A",
        "TH0B": "Storage Diode B",
        "Tm0P": "Mainboard Proximity",
        "TI0P": "I/O Board 1",
        "TI1P": "I/O Board 2",
    ]

    public init() {
        self.machineModel = Self.readHardwareModel()
        var opened: io_connect_t = 0
        if csmc_open(&opened) == 0 {
            self.conn = opened
            self.scanFans()
            self.scanTemperatureKeys()
        }
    }

    deinit {
        if conn != 0 {
            csmc_close(conn)
            conn = 0
        }
    }

    public var isConnected: Bool { conn != 0 }

    private static func readHardwareModel() -> String {
        var size: Int = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "Apple Mac" }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buf, &size, nil, 0) == 0 else { return "Apple Mac" }
        let model = String(cString: buf)
        return model.isEmpty ? "Apple Mac" : "Apple \(model)"
    }

    private func keyInfoLocked(_ key: String) -> SMCKeyData_keyInfo_t? {
        guard conn != 0 else { return nil }
        let fourCC = SMCCodec.fourCC(key)
        if let cached = keyInfoCache[fourCC] {
            return cached
        }
        var info = SMCKeyData_keyInfo_t()
        guard csmc_get_key_info(conn, fourCC, &info) == 0 else { return nil }
        keyInfoCache[fourCC] = info
        return info
    }

    private func readKey(_ key: String) -> (type: String, bytes: [UInt8])? {
        guard conn != 0, var info = keyInfoLocked(key) else { return nil }
        var res = SMCReadResult_t()
        guard csmc_read_key_with_info(conn, SMCCodec.fourCC(key), &info, &res) == 0 else { return nil }
        let count = Int(min(res.dataSize, 32))
        let arr: [UInt8] = withUnsafeBytes(of: &res.bytes) { Array($0.prefix(count)) }
        return (SMCCodec.fourCCString(res.dataType), arr)
    }

    private func keyInfo(_ key: String) -> (type: String, size: UInt32)? {
        guard let info = keyInfoLocked(key) else { return nil }
        return (SMCCodec.fourCCString(info.dataType), info.dataSize)
    }

    private func writeKey(_ key: String, bytes: [UInt8]) -> Bool {
        guard conn != 0, !bytes.isEmpty, var info = keyInfoLocked(key) else { return false }
        return bytes.withUnsafeBufferPointer { ptr in
            csmc_write_key_with_info(conn, SMCCodec.fourCC(key), &info, ptr.baseAddress, UInt32(bytes.count)) == 0
        }
    }

    private func readRpmKey(_ key: String) -> Double? {
        guard let result = readKey(key) else { return nil }
        switch result.type {
        case "fpe2":
            return SMCCodec.decodeFPE2(result.bytes)
        case "flt ":
            return SMCCodec.decodeFloat(result.bytes)
        default:
            return nil
        }
    }

    private func readTempKey(_ key: String) -> Double? {
        guard let result = readKey(key) else { return nil }
        let temp: Double?
        switch result.type {
        case "sp78":
            temp = SMCCodec.decodeSP78(result.bytes)
        case "flt ":
            temp = SMCCodec.decodeFloat(result.bytes)
        default:
            temp = nil
        }
        guard let t = temp, t > 1.0, t < 125.0 else { return nil }
        return (t * 10.0).rounded() / 10.0
    }

    private func scanFans() {
        fanDescriptors = []
        guard let fnumData = readKey("FNum"), let countByte = fnumData.bytes.first else { return }
        let count = Int(countByte)
        let isRoot = (geteuid() == 0)

        for idx in 0..<count {
            let label: String
            if let idData = readKey("F\(idx)ID"), let decoded = SMCCodec.decodeFanID(idData.bytes) {
                label = decoded
            } else {
                label = "Fan \(idx + 1)"
            }

            let minRpm = Int((readRpmKey("F\(idx)Mn") ?? 790.0).rounded())
            let maxRpm = Int((readRpmKey("F\(idx)Mx") ?? 1900.0).rounded())
            let usesModeKey = (keyInfo("F\(idx)Md") != nil)
            let tgInfo = keyInfo("F\(idx)Tg")
            let usesFloatRpm = (tgInfo?.type == "flt ")
            let canWrite = isRoot && tgInfo != nil && (usesModeKey || keyInfo("FS! ") != nil)

            fanDescriptors.append(
                FanDescriptor(
                    id: "smc_fan\(idx)",
                    index: idx,
                    label: label,
                    driver: "applesmc",
                    minRpm: max(0, minRpm),
                    maxRpm: max(minRpm + 100, maxRpm),
                    canWrite: canWrite,
                    usesModeKey: usesModeKey,
                    usesFloatRpm: usesFloatRpm
                )
            )
        }
    }

    private static func isControlSensorKey(_ key: String) -> Bool {
        if key == "TCXc" || key == "TC0D" || key == "TC0P" {
            return true
        }
        if key.hasPrefix("TC") && key.hasSuffix("c") && key != "TCSc" {
            return true
        }
        if key.hasPrefix("Tp") && key != "Tp0T" && key != "Tp0F" {
            return true
        }
        if key == "TG0D" || key == "TG0P" || key == "TG1D" || key == "TG1P" || key.hasPrefix("Tg") {
            return true
        }
        return false
    }

    private func scanTemperatureKeys() {
        discoveredTempKeys = []
        controlTempKeys = []
        guard let keyCountData = readKey("#KEY"),
              let total = SMCCodec.decodeUInt32(keyCountData.bytes) else {
            return
        }

        var allKeys: [String] = []
        allKeys.reserveCapacity(Int(total))
        for i in 0..<total {
            var rawKey: UInt32 = 0
            if csmc_key_at_index(conn, i, &rawKey) == 0 {
                let k = SMCCodec.fourCCString(rawKey)
                if k.hasPrefix("T") {
                    allKeys.append(k)
                }
            }
        }
        let keySet = Set(allKeys)

        for k in allKeys.sorted() {
            if Self.excludedTempKeys.contains(k) { continue }

            // Skip lowercase mirror keys (e.g. TG0d, TC0p, Tp0t) whenever an uppercase counterpart exists.
            if let last = k.last, last.isLowercase {
                let upperCandidate = String(k.dropLast()) + String(last).uppercased()
                if keySet.contains(upperCandidate) {
                    continue
                }
            }

            guard let info = keyInfo(k), info.type == "sp78" || info.type == "flt " else {
                continue
            }
            guard readTempKey(k) != nil else { continue }
            let label = Self.knownSensorLabels[k] ?? Self.fallbackLabel(for: k)
            let entry = (key: k, label: label)
            discoveredTempKeys.append(entry)
            if Self.isControlSensorKey(k) {
                controlTempKeys.append(entry)
            }
        }

        if controlTempKeys.isEmpty, let first = discoveredTempKeys.first {
            controlTempKeys.append(first)
        }
    }

    private static func fallbackLabel(for key: String) -> String {
        if key.hasPrefix("Tp") { return "SoC Performance (\(key))" }
        if key.hasPrefix("Tg") { return "GPU Sensor (\(key))" }
        if key.hasPrefix("TC") { return "CPU Sensor (\(key))" }
        if key.hasPrefix("TG") { return "GPU Sensor (\(key))" }
        if key.hasPrefix("TM") { return "Memory (\(key))" }
        if key.hasPrefix("TA") { return "Ambient (\(key))" }
        if key.hasPrefix("TH") { return "Storage (\(key))" }
        return "SMC \(key)"
    }

    private func isFanManual(_ fan: FanDescriptor) -> Bool {
        if fan.usesModeKey {
            if let md = readKey("F\(fan.index)Md"), let byte = md.bytes.first {
                return byte == 1
            }
            return false
        }
        if let fs = readKey("FS! "), let mask = SMCCodec.decodeUInt16(fs.bytes) {
            return (mask & UInt16(1 << fan.index)) != 0
        }
        return false
    }

    private func setFanManualMode(_ fan: FanDescriptor, manual: Bool) -> Bool {
        if isFanManual(fan) == manual {
            return true
        }
        if fan.usesModeKey {
            return writeKey("F\(fan.index)Md", bytes: [manual ? 1 : 0])
        }
        guard let fs = readKey("FS! "), var mask = SMCCodec.decodeUInt16(fs.bytes) else {
            return false
        }
        let bit = UInt16(1 << fan.index)
        if manual {
            mask |= bit
        } else {
            mask &= ~bit
        }
        return writeKey("FS! ", bytes: SMCCodec.encodeUInt16(mask))
    }

    public func getFanStatuses() -> [FanStatus] {
        lock.lock()
        defer { lock.unlock() }

        if conn == 0 {
            attemptReconnectLocked(force: false)
        }

        let statuses = readFanStatusesLocked()
        if conn != 0 && !fanDescriptors.isEmpty && statuses.allSatisfy({ $0.currentRpm == nil && $0.targetRpm == nil }) {
            if attemptReconnectLocked(force: false) {
                return readFanStatusesLocked()
            }
        }
        return statuses
    }

    private func readFanStatusesLocked() -> [FanStatus] {
        return fanDescriptors.map { fan in
            let curr = readRpmKey("F\(fan.index)Ac").map { Int($0.rounded()) }
            let tgt = readRpmKey("F\(fan.index)Tg").map { Int($0.rounded()) }
            let manual = isFanManual(fan)
            let pct: Double
            if let c = curr {
                pct = (rpmToPercent(Double(c), minRpm: fan.minRpm, maxRpm: fan.maxRpm) * 10.0).rounded() / 10.0
            } else if let t = tgt {
                pct = (rpmToPercent(Double(t), minRpm: fan.minRpm, maxRpm: fan.maxRpm) * 10.0).rounded() / 10.0
            } else {
                pct = 0.0
            }
            return FanStatus(
                id: fan.id,
                label: fan.label,
                driver: fan.driver,
                currentRpm: curr,
                targetRpm: tgt,
                minRpm: fan.minRpm,
                maxRpm: fan.maxRpm,
                percent: pct,
                manualMode: manual,
                canWrite: fan.canWrite
            )
        }
    }

    public func getTemperatures(source: String) -> TemperatureReport {
        getTemperatures(source: source, includeAllSensors: true)
    }

    public func getTemperatures(source: String, includeAllSensors: Bool) -> TemperatureReport {
        lock.lock()
        defer { lock.unlock() }

        if conn == 0 {
            attemptReconnectLocked(force: false)
        }

        var (sensors, byKey, cpuCores) = readTemperaturesLocked(includeAllSensors: includeAllSensors)
        if byKey.isEmpty && conn != 0 && attemptReconnectLocked(force: false) {
            (sensors, byKey, cpuCores) = readTemperaturesLocked(includeAllSensors: includeAllSensors)
        }

        let cpuTemp: Double
        let cpuLabel: String
        if let v = byKey["TCXc"] {
            cpuTemp = v
            cpuLabel = "CPU PECI (TCXc)"
        } else if let v = byKey["TC0D"] {
            cpuTemp = v
            cpuLabel = "CPU Die (TC0D)"
        } else if let maxCore = cpuCores.max() {
            cpuTemp = maxCore
            cpuLabel = "CPU Peak Core"
        } else if let v = byKey["TC0P"] {
            cpuTemp = v
            cpuLabel = "CPU Proximity (TC0P)"
        } else {
            let appleSiliconCpu = byKey.filter { $0.key.hasPrefix("Tp") && $0.key != "Tp0T" && $0.key != "Tp0F" }.values.max()
            if let asCpu = appleSiliconCpu {
                cpuTemp = asCpu
                cpuLabel = "Apple Silicon CPU"
            } else if let firstKey = byKey.keys.sorted().first, let firstVal = byKey[firstKey] {
                cpuTemp = firstVal
                cpuLabel = firstKey
            } else {
                cpuTemp = 0.0
                cpuLabel = "Unavailable"
            }
        }

        var gpuTemps: [GpuReading] = []
        if let g0 = byKey["TG0D"] ?? byKey["TG0P"] {
            let k = byKey["TG0D"] != nil ? "TG0D" : "TG0P"
            gpuTemps.append(GpuReading(id: "gpu1", name: "GPU 1 (\(k))", temp: g0))
        }
        if let g1 = byKey["TG1D"] ?? byKey["TG1P"] {
            let k = byKey["TG1D"] != nil ? "TG1D" : "TG1P"
            gpuTemps.append(GpuReading(id: "gpu2", name: "GPU 2 (\(k))", temp: g1))
        }
        if gpuTemps.isEmpty {
            let appleSiliconGpu = byKey.filter { $0.key.hasPrefix("Tg") }.values.max()
            if let asGpu = appleSiliconGpu {
                gpuTemps.append(GpuReading(id: "gpu1", name: "Apple Silicon GPU", temp: asGpu))
            }
        }

        var keyTemps: [Double] = []
        if cpuTemp > 0.0 { keyTemps.append(cpuTemp) }
        keyTemps.append(contentsOf: gpuTemps.map { $0.temp })

        let controlTemp: Double
        if source == "cpu" {
            controlTemp = cpuTemp
        } else if source.hasPrefix("gpu"), let idx = Int(source.dropFirst(3)), idx >= 1, idx <= gpuTemps.count {
            controlTemp = gpuTemps[idx - 1].temp
        } else if source == "average", !keyTemps.isEmpty {
            controlTemp = ((keyTemps.reduce(0.0, +) / Double(keyTemps.count)) * 10.0).rounded() / 10.0
        } else {
            controlTemp = keyTemps.max() ?? cpuTemp
        }

        return TemperatureReport(
            controlTemp: controlTemp,
            source: source,
            cpuTemp: cpuTemp,
            cpuLabel: cpuLabel,
            cpuCores: cpuCores,
            gpuTemps: gpuTemps,
            sensors: sensors
        )
    }

    private func readTemperaturesLocked(
        includeAllSensors: Bool
    ) -> (sensors: [SensorReading], byKey: [String: Double], cpuCores: [Double]) {
        var sensors: [SensorReading] = []
        var byKey: [String: Double] = [:]
        var cpuCores: [Double] = []

        let keysToRead = includeAllSensors ? discoveredTempKeys : controlTempKeys
        for entry in keysToRead {
            guard let t = readTempKey(entry.key) else { continue }
            byKey[entry.key] = t
            if includeAllSensors {
                sensors.append(
                    SensorReading(
                        id: entry.key,
                        chip: "AppleSMC",
                        label: entry.label,
                        temp: t,
                        crit: nil
                    )
                )
            }
            if entry.key.hasPrefix("TC"), entry.key.hasSuffix("c"), entry.key != "TCXc", entry.key != "TCSc" {
                cpuCores.append(t)
            }
        }
        return (sensors, byKey, cpuCores)
    }

    public func getSensorSources(gpuTemps: [GpuReading]) -> [SensorSourceOption] {
        var opts = [
            SensorSourceOption(
                id: "max",
                name: "Peak Component",
                desc: "Tracks the hottest detected CPU or GPU sensor"
            ),
            SensorSourceOption(
                id: "cpu",
                name: "CPU Only",
                desc: "Tracks CPU package or peak core temperature"
            ),
        ]
        for (idx, gpu) in gpuTemps.enumerated() {
            opts.append(
                SensorSourceOption(
                    id: "gpu\(idx + 1)",
                    name: gpu.name,
                    desc: "Tracks \(gpu.name) temperature"
                )
            )
        }
        if !gpuTemps.isEmpty {
            opts.append(
                SensorSourceOption(
                    id: "average",
                    name: "Thermal Average",
                    desc: "Averages detected CPU and GPU temperatures"
                )
            )
        }
        return opts
    }

    @discardableResult
    public func setFanPercent(fanId: String, percent: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let fan = fanDescriptors.first(where: { $0.id == fanId }), fan.canWrite else {
            return false
        }
        let targetRpm = Double(percentToRpm(percent, minRpm: fan.minRpm, maxRpm: fan.maxRpm))
        return applyFanRpmLocked(fan, rpm: targetRpm)
    }

    @discardableResult
    public func setFanRpm(fanId: String, rpm: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let fan = fanDescriptors.first(where: { $0.id == fanId }), fan.canWrite else {
            return false
        }
        let clamped = clamp(Double(rpm), min: Double(fan.minRpm), max: Double(fan.maxRpm))
        return applyFanRpmLocked(fan, rpm: clamped)
    }

    private func applyFanRpmLocked(_ fan: FanDescriptor, rpm: Double) -> Bool {
        let targetInt = Int(rpm.rounded())
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = lastFanWrite[fan.id],
           cached.manual,
           cached.targetRpm == targetInt,
           (now - cached.writtenAt) < Self.writeVerifyIntervalSec {
            return true
        }

        if let cached = lastFanWrite[fan.id], cached.manual {
            if (now - cached.writtenAt) >= Self.writeVerifyIntervalSec {
                if !isFanManual(fan) {
                    guard setFanManualMode(fan, manual: true) else {
                        lastFanWrite.removeValue(forKey: fan.id)
                        return false
                    }
                } else if cached.targetRpm == targetInt {
                    let liveTarget = readRpmKey("F\(fan.index)Tg").map { Int($0.rounded()) }
                    if liveTarget == targetInt {
                        lastFanWrite[fan.id] = (manual: true, targetRpm: targetInt, writtenAt: now)
                        return true
                    }
                }
            }
        } else {
            guard setFanManualMode(fan, manual: true) else {
                lastFanWrite.removeValue(forKey: fan.id)
                return false
            }
        }

        let encoded = fan.usesFloatRpm ? SMCCodec.encodeFloat(rpm) : SMCCodec.encodeFPE2(rpm)
        let ok = writeKey("F\(fan.index)Tg", bytes: encoded)
        if ok {
            lastFanWrite[fan.id] = (manual: true, targetRpm: targetInt, writtenAt: now)
        } else {
            lastFanWrite.removeValue(forKey: fan.id)
        }
        return ok
    }

    @discardableResult
    public func setFanFirmwareAuto(fanId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let fan = fanDescriptors.first(where: { $0.id == fanId }), fan.canWrite else {
            return false
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = lastFanWrite[fan.id],
           !cached.manual,
           (now - cached.writtenAt) < Self.writeVerifyIntervalSec {
            return true
        }
        let ok = setFanManualMode(fan, manual: false)
        if ok {
            lastFanWrite[fan.id] = (manual: false, targetRpm: nil, writtenAt: now)
        } else {
            lastFanWrite.removeValue(forKey: fan.id)
        }
        return ok
    }

    public func restoreFailsafe() {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        lastFanWrite.removeAll()
        for fan in fanDescriptors where fan.canWrite {
            if setFanManualMode(fan, manual: false) {
                lastFanWrite[fan.id] = (manual: false, targetRpm: nil, writtenAt: now)
            }
        }
    }

    public func invalidateWriteCache() {
        lock.lock()
        lastFanWrite.removeAll()
        lock.unlock()
    }

    public func reconnectIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        _ = attemptReconnectLocked(force: true)
    }

    @discardableResult
    private func attemptReconnectLocked(force: Bool) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if !force && lastReconnectAttemptAt > 0 && (now - lastReconnectAttemptAt) < Self.reconnectThrottleSec {
            return false
        }
        lastReconnectAttemptAt = now
        lastFanWrite.removeAll()
        if conn != 0 && readKey("FNum") != nil {
            return false
        }
        if conn != 0 {
            csmc_close(conn)
            conn = 0
        }
        keyInfoCache.removeAll()
        var opened: io_connect_t = 0
        if csmc_open(&opened) == 0 {
            conn = opened
            scanFans()
            scanTemperatureKeys()
            return true
        }
        return false
    }

    public func checkConflictingServices(force: Bool = false) -> [String] {
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        if !force && (now - conflictsCheckedAt) < Self.conflictsCacheTTL {
            let cached = conflictsCache
            lock.unlock()
            return cached
        }
        conflictsCheckedAt = now
        lock.unlock()

        let knownApps = [
            ("MacsFanControl", "Macs Fan Control"),
            ("TGPro", "TG Pro"),
            ("smcFanControl", "smcFanControl"),
        ]
        var found: [String] = []
        for (procName, displayName) in knownApps {
            if csmc_is_process_running(procName) != 0 {
                found.append(displayName)
            }
        }
        lock.lock()
        conflictsCache = found
        lock.unlock()
        return found
    }
}
