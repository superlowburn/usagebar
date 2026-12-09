import XCTest
import CryptoKit
@testable import UsageBarCore

final class AppUpdaterTests: XCTestCase {
    func testVersionComparison() {
        XCTAssertTrue(AppUpdater.isNewer("v1.2", than: "1.1"))
        XCTAssertTrue(AppUpdater.isNewer("1.1.1", than: "1.1"))
        XCTAssertTrue(AppUpdater.isNewer("2.0", than: "1.9.9"))
        XCTAssertFalse(AppUpdater.isNewer("1.1", than: "1.1"))
        XCTAssertFalse(AppUpdater.isNewer("v1.0.9", than: "1.1"))
    }

    func testDecodeReleaseFindsZipAsset() throws {
        let json = """
        {
          "tag_name": "v1.2.0",
          "html_url": "https://github.com/superlowburn/usagebar/releases/tag/v1.2.0",
          "body": "Adds live IsItLobotomized dots.",
          "assets": [
            { "name": "checksums.txt", "browser_download_url": "https://example.com/checksums.txt" },
            { "name": "UsageBar-1.2.0.zip", "browser_download_url": "https://example.com/UsageBar-1.2.0.zip" }
          ]
        }
        """.data(using: .utf8)!

        let rel = try AppUpdater.decodeRelease(json)
        XCTAssertEqual(rel.version, "1.2.0")
        XCTAssertEqual(rel.zipDownloadURL?.absoluteString, "https://example.com/UsageBar-1.2.0.zip")
    }

    func testDecodeReleaseFindsSHA256Asset() throws {
        let json = """
        {
          "tag_name": "v1.2.0",
          "html_url": "https://github.com/superlowburn/usagebar/releases/tag/v1.2.0",
          "body": "",
          "assets": [
            { "name": "UsageBar-1.2.0.zip", "browser_download_url": "https://example.com/UsageBar-1.2.0.zip" },
            { "name": "UsageBar-1.2.0.zip.sha256", "browser_download_url": "https://example.com/UsageBar-1.2.0.zip.sha256" }
          ]
        }
        """.data(using: .utf8)!

        let rel = try AppUpdater.decodeRelease(json)
        XCTAssertEqual(rel.sha256URL?.absoluteString, "https://example.com/UsageBar-1.2.0.zip.sha256")
    }

    func testDecodeReleaseWithoutSHA256AssetLeavesNil() throws {
        let json = """
        {
          "tag_name": "v1.2.0",
          "html_url": "https://github.com/superlowburn/usagebar/releases/tag/v1.2.0",
          "body": "",
          "assets": [
            { "name": "UsageBar-1.2.0.zip", "browser_download_url": "https://example.com/UsageBar-1.2.0.zip" }
          ]
        }
        """.data(using: .utf8)!

        let rel = try AppUpdater.decodeRelease(json)
        XCTAssertNil(rel.sha256URL)
    }

    func testVerifySHA256() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("usagebar-sha-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("payload.bin")
        let payload = Data("hello world".utf8)
        try payload.write(to: fileURL)
        let expected = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()

        XCTAssertTrue(try AppUpdater.verifySHA256(fileURL: fileURL, expectedHex: expected))
        XCTAssertTrue(try AppUpdater.verifySHA256(fileURL: fileURL, expectedHex: "\(expected)  UsageBar.app.zip"))
        XCTAssertFalse(try AppUpdater.verifySHA256(fileURL: fileURL, expectedHex: String(repeating: "0", count: 64)))
    }

    func testResolveInstallTargetUpdatesRunningAppInPlace() {
        let home = URL(fileURLWithPath: "/Users/testuser", isDirectory: true)

        // Running from /Applications/UsageBar.app updates /Applications/UsageBar.app in place.
        let sysBundle = URL(fileURLWithPath: "/Applications/UsageBar.app", isDirectory: true)
        XCTAssertEqual(
            AppUpdater.resolveInstallTarget(currentBundleURL: sysBundle, homeDirectory: home, isWritableDirectory: { _ in true }),
            sysBundle.standardizedFileURL
        )

        // Running from ~/Applications/UsageBar.app updates ~/Applications/UsageBar.app in place.
        let userBundle = URL(fileURLWithPath: "/Users/testuser/Applications/UsageBar.app", isDirectory: true)
        XCTAssertEqual(
            AppUpdater.resolveInstallTarget(currentBundleURL: userBundle, homeDirectory: home, isWritableDirectory: { _ in true }),
            userBundle.standardizedFileURL
        )

        // Running from a mounted DMG or AppTranslocation falls back to /Applications (if writable) or ~/Applications.
        let dmgBundle = URL(fileURLWithPath: "/Volumes/UsageBar/UsageBar.app", isDirectory: true)
        XCTAssertEqual(
            AppUpdater.resolveInstallTarget(currentBundleURL: dmgBundle, homeDirectory: home, isWritableDirectory: { _ in true }),
            URL(fileURLWithPath: "/Applications/UsageBar.app", isDirectory: true).standardizedFileURL
        )
        XCTAssertEqual(
            AppUpdater.resolveInstallTarget(currentBundleURL: dmgBundle, homeDirectory: home, isWritableDirectory: { $0.path != "/Applications" }),
            URL(fileURLWithPath: "/Users/testuser/Applications/UsageBar.app", isDirectory: true).standardizedFileURL
        )
    }
}
