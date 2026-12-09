import Foundation

public struct UpdateRelease: Sendable, Equatable {
    public let version: String
    public let tagName: String
    public let htmlURL: URL
    public let zipDownloadURL: URL?
    public let notes: String

    public init(version: String, tagName: String, htmlURL: URL, zipDownloadURL: URL?, notes: String = "") {
        self.version = version
        self.tagName = tagName
        self.htmlURL = htmlURL
        self.zipDownloadURL = zipDownloadURL
        self.notes = notes
    }
}

public enum AppUpdaterError: LocalizedError {
    case invalidResponse
    case noBinaryArchive
    case extractFailed(String)
    case missingAppBundle
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse: return "Could not read latest release from GitHub."
        case .noBinaryArchive: return "No downloadable UsageBar.app.zip attached to this release."
        case .extractFailed(let msg): return "Could not unpack update: \(msg)"
        case .missingAppBundle: return "Downloaded archive did not contain UsageBar.app."
        case .installFailed(let msg): return "Could not install update: \(msg)"
        }
    }
}

public enum AppUpdater {
    public static let defaultReleasesAPI = URL(string: "https://api.github.com/repos/superlowburn/usagebar/releases/latest")!
    public static let releasesPageURL = URL(string: "https://github.com/superlowburn/usagebar/releases")!

    private struct GitHubRelease: Decodable {
        let tag_name: String
        let html_url: String
        let body: String?
        let assets: [Asset]?

        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
    }

    public static func currentVersion(bundle: Bundle = .main) -> String {
        (bundle.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.1"
    }

    public static func normalizeVersion(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
    }

    /// Returns true if `candidate` is strictly newer than `current` (numeric dot-separated comparison).
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = normalizeVersion(candidate).split(separator: ".").map { Int($0) ?? 0 }
        let b = normalizeVersion(current).split(separator: ".").map { Int($0) ?? 0 }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let va = i < a.count ? a[i] : 0
            let vb = i < b.count ? b[i] : 0
            if va != vb { return va > vb }
        }
        return false
    }

    public static func decodeRelease(_ data: Data) throws -> UpdateRelease {
        let raw = try JSONDecoder().decode(GitHubRelease.self, from: data)
        guard let htmlURL = URL(string: raw.html_url) else { throw AppUpdaterError.invalidResponse }
        let zipAsset = raw.assets?.first {
            let lower = $0.name.lowercased()
            return lower.hasSuffix(".zip") && lower.contains("usagebar")
        } ?? raw.assets?.first { $0.name.lowercased().hasSuffix(".zip") }
        let zipURL = zipAsset.flatMap { URL(string: $0.browser_download_url) }
        return UpdateRelease(
            version: normalizeVersion(raw.tag_name),
            tagName: raw.tag_name,
            htmlURL: htmlURL,
            zipDownloadURL: zipURL,
            notes: raw.body ?? ""
        )
    }

    public static func checkLatest(
        currentVersion: String = currentVersion(),
        apiURL: URL = defaultReleasesAPI,
        timeout: TimeInterval = 8
    ) async throws -> UpdateRelease? {
        var req = URLRequest(url: apiURL, timeoutInterval: timeout)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("UsageBar/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw AppUpdaterError.invalidResponse }
        if http.statusCode == 404 {
            // Repo has no published GitHub releases yet.
            return nil
        }
        guard (200..<300).contains(http.statusCode) else { throw AppUpdaterError.invalidResponse }
        let release = try decodeRelease(data)
        return isNewer(release.version, than: currentVersion) ? release : nil
    }

    /// Resolves which `.app` bundle an update should replace.
    /// Prefers updating the currently running `.app` bundle in place (so `/Applications/UsageBar.app`
    /// or a custom folder stays in one place instead of spawning a second copy in `~/Applications`),
    /// falling back to `/Applications/UsageBar.app` (if writable) or `~/Applications/UsageBar.app`
    /// when running unbundled, translocated, or from a read-only volume.
    public static func resolveInstallTarget(
        currentBundleURL: URL = Bundle.main.bundleURL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        isWritableDirectory: (URL) -> Bool = { FileManager.default.isWritableFile(atPath: $0.path) }
    ) -> URL {
        let standardized = currentBundleURL.standardizedFileURL
        let path = standardized.path
        if standardized.pathExtension.lowercased() == "app",
           !path.hasPrefix("/Volumes/"),
           !path.contains("/AppTranslocation/") {
            let parent = standardized.deletingLastPathComponent()
            if isWritableDirectory(parent) {
                return standardized
            }
        }

        let systemApps = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if isWritableDirectory(systemApps) {
            return systemApps.appendingPathComponent("UsageBar.app", isDirectory: true)
        }
        return homeDirectory
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("UsageBar.app", isDirectory: true)
    }

    /// Downloads the release .zip, extracts UsageBar.app, replaces `targetAppURL` (defaulting to the running `.app` in place), and returns the installed app URL.
    public static func downloadAndInstall(
        release: UpdateRelease,
        targetAppURL: URL? = nil
    ) async throws -> URL {
        guard let zipURL = release.zipDownloadURL else { throw AppUpdaterError.noBinaryArchive }

        var req = URLRequest(url: zipURL, timeoutInterval: 60)
        req.setValue("UsageBar-Updater", forHTTPHeaderField: "User-Agent")
        let (tempZip, response) = try await URLSession.shared.download(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AppUpdaterError.invalidResponse
        }

        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("usagebar-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging); try? fm.removeItem(at: tempZip) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-xk", tempZip.path, staging.path]
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "ditto exit \(proc.terminationStatus)"
            throw AppUpdaterError.extractFailed(errText.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        let extractedApp = findAppBundle(in: staging)
        guard let sourceApp = extractedApp,
              fm.isExecutableFile(atPath: sourceApp.appendingPathComponent("Contents/MacOS/UsageBar").path) else {
            throw AppUpdaterError.missingAppBundle
        }

        let destination = (targetAppURL ?? resolveInstallTarget()).standardizedFileURL
        let installDirectory = destination.deletingLastPathComponent()
        if !fm.fileExists(atPath: installDirectory.path) {
            try fm.createDirectory(at: installDirectory, withIntermediateDirectories: true)
        }
        let backup = installDirectory.appendingPathComponent("\(destination.lastPathComponent).prev", isDirectory: true)

        do {
            try? fm.removeItem(at: backup)
            if fm.fileExists(atPath: destination.path) {
                try fm.moveItem(at: destination, to: backup)
            }
            try fm.moveItem(at: sourceApp, to: destination)
            try? fm.removeItem(at: backup)
            return destination
        } catch {
            // Roll back on failure
            if !fm.fileExists(atPath: destination.path), fm.fileExists(atPath: backup.path) {
                try? fm.moveItem(at: backup, to: destination)
            }
            throw AppUpdaterError.installFailed(error.localizedDescription)
        }
    }

    private static func findAppBundle(in root: URL) -> URL? {
        let direct = root.appendingPathComponent("UsageBar.app", isDirectory: true)
        if FileManager.default.fileExists(atPath: direct.path) { return direct }
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            return nil
        }
        for case let url as URL in enumerator {
            if url.lastPathComponent == "UsageBar.app" { return url }
        }
        return nil
    }
}
