import Foundation
import os

private let updaterLogger = Logger(subsystem: "com.mevocore.kit", category: "Updater")

public enum AppVersionInfo {
    public static let repositoryOwner = "pyjamacafe"
    public static let repositoryName = "MevoCore"
    public static let fallbackVersion = "1.4.0"

    public static var latestReleaseAPIURL: URL {
        URL(string: "https://api.github.com/repos/\(repositoryOwner)/\(repositoryName)/releases/latest")!
    }

    public static var releasesPageURL: URL {
        URL(string: "https://github.com/\(repositoryOwner)/\(repositoryName)/releases")!
    }

    public static var currentVersionString: String {
        if let bundleVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           !bundleVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return bundleVersion
        }
        return fallbackVersion
    }

    public static var currentVersion: SemanticVersion {
        SemanticVersion(parsing: currentVersionString) ?? SemanticVersion(major: 1, minor: 4, patch: 0)
    }
}

public struct SemanticVersion: Sendable, Codable, Equatable, Comparable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    public init?(parsing raw: String) {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        guard !cleaned.isEmpty else { return nil }

        let buildSplit = cleaned.split(separator: "+", maxSplits: 1)
        let withoutBuild = String(buildSplit[0])
        let preSplit = withoutBuild.split(separator: "-", maxSplits: 1)
        let coreParts = preSplit[0].split(separator: ".")
        guard !coreParts.isEmpty, coreParts.count <= 3 else { return nil }

        guard let maj = Int(coreParts[0]), maj >= 0 else { return nil }
        let minVal: Int
        if coreParts.count >= 2 {
            guard let m = Int(coreParts[1]), m >= 0 else { return nil }
            minVal = m
        } else {
            minVal = 0
        }
        let patVal: Int
        if coreParts.count >= 3 {
            guard let p = Int(coreParts[2]), p >= 0 else { return nil }
            patVal = p
        } else {
            patVal = 0
        }

        self.major = maj
        self.minor = minVal
        self.patch = patVal
        self.prerelease = preSplit.count > 1 ? String(preSplit[1]) : nil
    }

    public var description: String {
        let base = "\(major).\(minor).\(patch)"
        if let prerelease, !prerelease.isEmpty {
            return "\(base)-\(prerelease)"
        }
        return base
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil): return false
        case (nil, .some): return false
        case (.some, nil): return true
        case (.some(let l), .some(let r)): return l.localizedStandardCompare(r) == .orderedAscending
        }
    }
}

public struct GitHubReleaseAsset: Sendable, Codable, Equatable {
    public let name: String
    public let browserDownloadURL: URL
    public let size: Int

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
    }

    public init(name: String, browserDownloadURL: URL, size: Int) {
        self.name = name
        self.browserDownloadURL = browserDownloadURL
        self.size = size
    }
}

public struct GitHubRelease: Sendable, Codable, Equatable {
    public let tagName: String
    public let name: String?
    public let body: String?
    public let htmlURL: URL
    public let publishedAt: String?
    public let assets: [GitHubReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case assets
    }

    public init(
        tagName: String,
        name: String? = nil,
        body: String? = nil,
        htmlURL: URL,
        publishedAt: String? = nil,
        assets: [GitHubReleaseAsset] = []
    ) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.assets = assets
    }

    public var semanticVersion: SemanticVersion? {
        SemanticVersion(parsing: tagName)
    }

    public var appDmgAsset: GitHubReleaseAsset? {
        assets.first { $0.name.localizedCaseInsensitiveContains("MevoCoreControl") && $0.name.lowercased().hasSuffix(".dmg") }
            ?? assets.first { $0.name.lowercased().hasSuffix(".dmg") }
    }

    public var appZipAsset: GitHubReleaseAsset? {
        assets.first { $0.name.localizedCaseInsensitiveContains("MevoCoreControl") && $0.name.lowercased().hasSuffix(".zip") }
            ?? assets.first { $0.name.lowercased().hasSuffix(".zip") }
    }

    public var installableAppAsset: GitHubReleaseAsset? {
        appZipAsset ?? appDmgAsset
    }

    public var cliArchiveAsset: GitHubReleaseAsset? {
        assets.first { $0.name.localizedCaseInsensitiveContains("mevoctl") && $0.name.lowercased().hasSuffix(".tar.gz") }
    }
}

public enum UpdateCheckResult: Sendable, Equatable {
    case upToDate(current: SemanticVersion, latest: SemanticVersion)
    case updateAvailable(current: SemanticVersion, latest: SemanticVersion, release: GitHubRelease)
    case noReleasesPublished
}

public enum UpdateInstallOutcome: Sendable, Equatable {
    case relaunching(targetAppURL: URL)
    case downloadedToStaging(appURL: URL)
}

public enum UpdateError: Error, LocalizedError, Sendable {
    case httpError(statusCode: Int)
    case invalidReleaseVersion(String)
    case missingAppAsset
    case extractionFailed(String)
    case verificationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .httpError(let code): "GitHub Releases check failed (HTTP \(code))."
        case .invalidReleaseVersion(let tag): "Could not parse release version tag '\(tag)'."
        case .missingAppAsset: "Release does not contain a MevoCoreControl macOS .dmg or .zip installer."
        case .extractionFailed(let msg): "Failed to unpack update archive: \(msg)"
        case .verificationFailed(let msg): "Downloaded app bundle failed verification: \(msg)"
        }
    }
}

public struct ReleaseUpdater: Sendable {
    public let latestReleaseURL: URL

    public init(latestReleaseURL: URL = AppVersionInfo.latestReleaseAPIURL) {
        self.latestReleaseURL = latestReleaseURL
    }

    public func checkForUpdates(
        currentVersion: SemanticVersion = AppVersionInfo.currentVersion
    ) async throws -> UpdateCheckResult {
        var request = URLRequest(url: latestReleaseURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MevoCore/\(currentVersion.description)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.httpError(statusCode: -1)
        }
        if http.statusCode == 404 {
            return .noReleasesPublished
        }
        guard (200...299).contains(http.statusCode) else {
            throw UpdateError.httpError(statusCode: http.statusCode)
        }

        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        guard let latest = release.semanticVersion else {
            throw UpdateError.invalidReleaseVersion(release.tagName)
        }

        if latest > currentVersion {
            return .updateAvailable(current: currentVersion, latest: latest, release: release)
        }
        return .upToDate(current: currentVersion, latest: latest)
    }

    /// Downloads the release `.zip` or `.dmg`, extracts and verifies `MevoCoreControl.app`, and either
    /// replaces the currently running writable `.app` bundle (spawning a clean relauncher)
    /// or returns the extracted `.app` URL in staging for manual installation.
    public func downloadAndInstallAppUpdate(
        release: GitHubRelease,
        currentBundleURL: URL = Bundle.main.bundleURL
    ) async throws -> UpdateInstallOutcome {
        guard let asset = release.installableAppAsset else {
            throw UpdateError.missingAppAsset
        }

        var request = URLRequest(url: asset.browserDownloadURL)
        request.setValue("MevoCore/\(AppVersionInfo.currentVersionString)", forHTTPHeaderField: "User-Agent")
        let (tempDownloadURL, response) = try await URLSession.shared.download(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw UpdateError.httpError(statusCode: http.statusCode)
        }

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("MevoCoreUpdate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

        let stagedFile = stagingRoot.appendingPathComponent(asset.name)
        try FileManager.default.moveItem(at: tempDownloadURL, to: stagedFile)

        let extractDir = stagingRoot.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        if asset.name.lowercased().hasSuffix(".dmg") {
            let mountPoint = stagingRoot.appendingPathComponent("mnt", isDirectory: true)
            try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
            try runTool("/usr/bin/hdiutil", arguments: ["attach", stagedFile.path, "-nobrowse", "-readonly", "-mountpoint", mountPoint.path])
            defer {
                _ = try? runTool("/usr/bin/hdiutil", arguments: ["detach", mountPoint.path, "-force"])
            }
            guard let mountedApp = findAppBundle(in: mountPoint) else {
                throw UpdateError.extractionFailed("MevoCoreControl.app was not found inside \(asset.name).")
            }
            let copiedApp = extractDir.appendingPathComponent(mountedApp.lastPathComponent)
            try runTool("/usr/bin/ditto", arguments: [mountedApp.path, copiedApp.path])
        } else {
            try runTool("/usr/bin/ditto", arguments: ["-xk", stagedFile.path, extractDir.path])
        }

        guard let extractedApp = findAppBundle(in: extractDir) else {
            throw UpdateError.extractionFailed("MevoCoreControl.app was not found inside \(asset.name).")
        }

        // Verify bundle signature integrity before replacing.
        do {
            try runTool("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", extractedApp.path])
        } catch {
            throw UpdateError.verificationFailed(error.localizedDescription)
        }

        let isRunningAppBundle = currentBundleURL.pathExtension.lowercased() == "app"
        let parentDir = currentBundleURL.deletingLastPathComponent()
        let isWritableTarget = isRunningAppBundle && FileManager.default.isWritableFile(atPath: parentDir.path)

        guard isWritableTarget else {
            updaterLogger.info("Current bundle is not writable in-place; leaving verified update at \(extractedApp.path, privacy: .public)")
            return .downloadedToStaging(appURL: extractedApp)
        }

        let pid = ProcessInfo.processInfo.processIdentifier
        let scriptURL = stagingRoot.appendingPathComponent("apply-update.sh")
        let script = """
        #!/bin/sh
        set -e
        TARGET="$1"
        SOURCE="$2"
        STAGING="$3"
        OLD_PID="$4"
        while kill -0 "$OLD_PID" 2>/dev/null; do
          sleep 0.2
        done
        rm -rf "$TARGET"
        mv "$SOURCE" "$TARGET"
        /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
        open "$TARGET"
        rm -rf "$STAGING"
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = [scriptURL.path, currentBundleURL.path, extractedApp.path, stagingRoot.path, String(pid)]
        try launcher.run()

        updaterLogger.info("Spawned updater relauncher for \(currentBundleURL.path, privacy: .public)")
        return .relaunching(targetAppURL: currentBundleURL)
    }

    private func findAppBundle(in directory: URL) -> URL? {
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            if let direct = items.first(where: { $0.pathExtension.lowercased() == "app" }) {
                return direct
            }
            for item in items {
                if let nested = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil),
                   let app = nested.first(where: { $0.pathExtension.lowercased() == "app" }) {
                    return app
                }
            }
        }
        return nil
    }

    private func runTool(_ path: String, arguments: [String]) throws {
        let proc = Process()
        let errPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(proc.terminationStatus)"
            throw UpdateError.extractionFailed(errText)
        }
    }
}
