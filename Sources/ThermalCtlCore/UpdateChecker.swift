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

import CryptoKit
import Foundation

public enum AppVersion {
    public static let current = "1.1.3"

    public static func currentAppVersion(bundle: Bundle = .main) -> String {
        if let ver = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
           !ver.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ver.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return current
    }
}

public struct SemanticVersion: Comparable, Equatable, CustomStringConvertible, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public var description: String {
        "\(major).\(minor).\(patch)"
    }

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        // Stable releases only: reject pre-release/build suffixes.
        guard !trimmed.isEmpty, !trimmed.contains("-"), !trimmed.contains("+") else {
            return nil
        }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else {
            return nil
        }
        guard let maj = Int(parts[0]), let min = Int(parts[1]),
              maj >= 0, min >= 0 else {
            return nil
        }
        let pat: Int
        if parts.count == 3 {
            guard let p = Int(parts[2]), p >= 0 else { return nil }
            pat = p
        } else {
            pat = 0
        }
        self.major = maj
        self.minor = min
        self.patch = pat
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct UpdateRelease: Equatable, Sendable {
    public let version: String
    public let tagName: String
    public let releaseNotes: String
    public let htmlURL: URL
    public let pkgAssetName: String?
    public let pkgDownloadURL: URL?
    public let checksumsURL: URL?
    public let publishedAt: String?

    public init(
        version: String,
        tagName: String,
        releaseNotes: String,
        htmlURL: URL,
        pkgAssetName: String?,
        pkgDownloadURL: URL?,
        checksumsURL: URL?,
        publishedAt: String?
    ) {
        self.version = version
        self.tagName = tagName
        self.releaseNotes = releaseNotes
        self.htmlURL = htmlURL
        self.pkgAssetName = pkgAssetName
        self.pkgDownloadURL = pkgDownloadURL
        self.checksumsURL = checksumsURL
        self.publishedAt = publishedAt
    }
}

public enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(currentVersion: String)
    case updateAvailable(UpdateRelease)
    case failed(String)
}

public final class UpdatePreferences {
    private enum Keys {
        static let autoCheckEnabled = "updater.auto_check_enabled"
        static let skippedVersion = "updater.skipped_version"
        static let lastCheckedAt = "updater.last_checked_at"
    }

    private let defaults: UserDefaults

    public init(suiteName: String? = nil) {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            self.defaults = suite
        } else {
            self.defaults = .standard
        }
    }

    public var autoCheckEnabled: Bool {
        get { defaults.bool(forKey: Keys.autoCheckEnabled) }
        set { defaults.set(newValue, forKey: Keys.autoCheckEnabled) }
    }

    public var skippedVersion: String? {
        get { defaults.string(forKey: Keys.skippedVersion) }
        set {
            if let newValue, !newValue.isEmpty {
                defaults.set(newValue, forKey: Keys.skippedVersion)
            } else {
                defaults.removeObject(forKey: Keys.skippedVersion)
            }
        }
    }

    public var lastCheckedAt: Date? {
        get {
            let ts = defaults.double(forKey: Keys.lastCheckedAt)
            return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
        }
        set {
            if let newValue {
                defaults.set(newValue.timeIntervalSince1970, forKey: Keys.lastCheckedAt)
            } else {
                defaults.removeObject(forKey: Keys.lastCheckedAt)
            }
        }
    }

    public func shouldRunAutoCheck(now: Date = Date(), interval: TimeInterval = 86400) -> Bool {
        guard autoCheckEnabled else { return false }
        guard let last = lastCheckedAt else { return true }
        return now.timeIntervalSince(last) >= interval
    }
}

public enum UpdateVerifierError: LocalizedError {
    case disallowedURL(String)
    case missingArtifact(String)
    case checksumMissing(String)
    case checksumMismatch(expected: String, actual: String)
    case signatureInvalid(String)
    case downloadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .disallowedURL(let url):
            return "Blocked download URL outside GitHub release hosts: \(url)"
        case .missingArtifact(let detail):
            return "Release is missing required installer or checksum artifact: \(detail)"
        case .checksumMissing(let name):
            return "SHA256SUMS.txt does not contain an entry for \(name)."
        case .checksumMismatch(let expected, let actual):
            return "SHA-256 verification failed (expected \(expected.prefix(12))..., got \(actual.prefix(12))...)."
        case .signatureInvalid(let detail):
            return "Installer signature verification failed: \(detail)"
        case .downloadFailed(let detail):
            return "Update download failed: \(detail)"
        }
    }
}

public enum UpdateVerifier {
    public static func isAllowedURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        if host == "github.com" || host == "api.github.com" {
            return true
        }
        return host.hasSuffix(".githubusercontent.com")
    }

    public static func isAllowedMetadataURL(_ url: URL) -> Bool {
        if isAllowedURL(url) {
            return true
        }
        return url.scheme?.lowercased() == "https" && url.host?.lowercased() == "updates.patchcraft.dev"
    }

    public static func parseSHA256Sums(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2 else { continue }
            let digest = String(parts[0]).lowercased()
            guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else { continue }
            var name = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if name.hasPrefix("*") {
                name.removeFirst()
            }
            let base = (name as NSString).lastPathComponent
            if !base.isEmpty {
                result[base] = digest
            }
        }
        return result
    }

    public static func sha256Hex(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65536)
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func verifyPackageSignature(pkgURL: URL) -> Result<Void, Error> {
        let checks: [(String, [String])] = [
            ("/usr/sbin/pkgutil", ["--check-signature", pkgURL.path]),
            ("/usr/sbin/spctl", ["-a", "-vv", "-t", "install", pkgURL.path]),
        ]
        for (tool, args) in checks {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: tool)
            proc.arguments = args
            let errPipe = Pipe()
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            do {
                try proc.run()
                proc.waitUntilExit()
                if proc.terminationStatus != 0 {
                    let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    let outStr = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    let detail = (errStr.isEmpty ? outStr : errStr).trimmingCharacters(in: .whitespacesAndNewlines)
                    return .failure(UpdateVerifierError.signatureInvalid(detail.isEmpty ? "\(tool) exited \(proc.terminationStatus)" : detail))
                }
            } catch {
                return .failure(UpdateVerifierError.signatureInvalid(error.localizedDescription))
            }
        }
        return .success(())
    }
}

public final class GitHubUpdateClient: @unchecked Sendable {
    public static let proxyLatestReleaseURL = URL(string: "https://updates.patchcraft.dev/thermalctl/releases/latest")!
    public static let defaultLatestReleaseURL = URL(string: "https://api.github.com/repos/cook0001/ThermalCtl/releases/latest")!

    private let latestReleaseURL: URL
    private let fallbackReleaseURL: URL?
    private let session: URLSession

    public init(
        latestReleaseURL: URL = GitHubUpdateClient.proxyLatestReleaseURL,
        fallbackReleaseURL: URL? = GitHubUpdateClient.defaultLatestReleaseURL,
        session: URLSession? = nil
    ) {
        self.latestReleaseURL = latestReleaseURL
        self.fallbackReleaseURL = (fallbackReleaseURL == latestReleaseURL) ? nil : fallbackReleaseURL
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 15
            cfg.timeoutIntervalForResource = 120
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: cfg)
        }
    }

    public static func parseLatestReleaseJSON(_ data: Data, currentVersion: String) -> UpdateCheckResult {
        guard let currentSemver = SemanticVersion(currentVersion) else {
            return .failed("Invalid current version: \(currentVersion)")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failed("Invalid GitHub release payload")
        }
        if (obj["draft"] as? Bool) == true || (obj["prerelease"] as? Bool) == true {
            return .upToDate(currentVersion: currentSemver.description)
        }
        guard let tagName = obj["tag_name"] as? String,
              let remoteSemver = SemanticVersion(tagName) else {
            return .upToDate(currentVersion: currentSemver.description)
        }
        guard remoteSemver > currentSemver else {
            return .upToDate(currentVersion: currentSemver.description)
        }
        guard let htmlStr = obj["html_url"] as? String,
              let htmlURL = URL(string: htmlStr),
              UpdateVerifier.isAllowedURL(htmlURL) else {
            return .failed("Release URL is missing or disallowed")
        }

        var pkgName: String?
        var pkgURL: URL?
        var checksumsURL: URL?

        if let assets = obj["assets"] as? [[String: Any]] {
            for asset in assets {
                guard let name = asset["name"] as? String,
                      let urlStr = asset["browser_download_url"] as? String,
                      let assetURL = URL(string: urlStr),
                      UpdateVerifier.isAllowedURL(assetURL) else {
                    continue
                }
                if name == "SHA256SUMS.txt" {
                    checksumsURL = assetURL
                } else if name.hasPrefix("ThermalCtl-") && name.hasSuffix("-mac-universal.pkg") {
                    pkgName = name
                    pkgURL = assetURL
                }
            }
        }

        let release = UpdateRelease(
            version: remoteSemver.description,
            tagName: tagName,
            releaseNotes: (obj["body"] as? String) ?? "",
            htmlURL: htmlURL,
            pkgAssetName: pkgName,
            pkgDownloadURL: pkgURL,
            checksumsURL: checksumsURL,
            publishedAt: obj["published_at"] as? String
        )
        return .updateAvailable(release)
    }

    public func checkForUpdates(currentVersion: String = AppVersion.currentAppVersion()) async -> UpdateCheckResult {
        var candidates: [URL] = [latestReleaseURL]
        if let fallbackReleaseURL {
            candidates.append(fallbackReleaseURL)
        }
        var lastError = "Disallowed update endpoint"
        for endpoint in candidates {
            guard UpdateVerifier.isAllowedMetadataURL(endpoint) else {
                lastError = "Disallowed update endpoint"
                continue
            }
            var req = URLRequest(url: endpoint)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("ThermalCtl/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            do {
                let (data, response) = try await session.data(for: req)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    lastError = "Update endpoint returned HTTP \(http.statusCode)"
                    continue
                }
                return Self.parseLatestReleaseJSON(data, currentVersion: currentVersion)
            } catch {
                lastError = error.localizedDescription
            }
        }
        return .failed(lastError)
    }

    public func downloadAndVerifyPackage(
        release: UpdateRelease,
        cacheDir: URL? = nil,
        verifySignature: Bool = true
    ) async throws -> URL {
        guard let pkgName = release.pkgAssetName,
              let pkgURL = release.pkgDownloadURL else {
            throw UpdateVerifierError.missingArtifact("universal .pkg installer")
        }
        guard let checksumsURL = release.checksumsURL else {
            throw UpdateVerifierError.missingArtifact("SHA256SUMS.txt")
        }
        guard UpdateVerifier.isAllowedURL(pkgURL) else {
            throw UpdateVerifierError.disallowedURL(pkgURL.absoluteString)
        }
        guard UpdateVerifier.isAllowedURL(checksumsURL) else {
            throw UpdateVerifierError.disallowedURL(checksumsURL.absoluteString)
        }

        var sumReq = URLRequest(url: checksumsURL)
        sumReq.setValue("ThermalCtl/\(release.version)", forHTTPHeaderField: "User-Agent")
        let (sumData, sumResp) = try await session.data(for: sumReq)
        if let http = sumResp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw UpdateVerifierError.downloadFailed("HTTP \(http.statusCode) fetching SHA256SUMS.txt")
        }
        guard let sumText = String(data: sumData, encoding: .utf8) else {
            throw UpdateVerifierError.checksumMissing(pkgName)
        }
        let sums = UpdateVerifier.parseSHA256Sums(sumText)
        guard let expectedHash = sums[pkgName] else {
            throw UpdateVerifierError.checksumMissing(pkgName)
        }

        let targetDir = cacheDir ?? URL(fileURLWithPath: "\(NSHomeDirectory())/Library/Caches/ThermalCtl/updates", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        // Remove older cached .pkg installers before staging the new one.
        if let entries = try? FileManager.default.contentsOfDirectory(at: targetDir, includingPropertiesForKeys: nil) {
            for item in entries where item.pathExtension == "pkg" || item.pathExtension == "tmp" {
                try? FileManager.default.removeItem(at: item)
            }
        }

        var pkgReq = URLRequest(url: pkgURL)
        pkgReq.setValue("ThermalCtl/\(release.version)", forHTTPHeaderField: "User-Agent")
        let (downloadedTmp, pkgResp) = try await session.download(for: pkgReq)
        if let http = pkgResp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: downloadedTmp)
            throw UpdateVerifierError.downloadFailed("HTTP \(http.statusCode) downloading \(pkgName)")
        }

        let stagedTmp = targetDir.appendingPathComponent("\(pkgName).tmp")
        try? FileManager.default.removeItem(at: stagedTmp)
        try FileManager.default.moveItem(at: downloadedTmp, to: stagedTmp)

        let actualHash = try UpdateVerifier.sha256Hex(fileURL: stagedTmp)
        guard actualHash == expectedHash else {
            try? FileManager.default.removeItem(at: stagedTmp)
            throw UpdateVerifierError.checksumMismatch(expected: expectedHash, actual: actualHash)
        }

        if verifySignature {
            if case .failure(let err) = UpdateVerifier.verifyPackageSignature(pkgURL: stagedTmp) {
                try? FileManager.default.removeItem(at: stagedTmp)
                throw err
            }
        }

        let finalURL = targetDir.appendingPathComponent(pkgName)
        try? FileManager.default.removeItem(at: finalURL)
        try FileManager.default.moveItem(at: stagedTmp, to: finalURL)
        return finalURL
    }
}
