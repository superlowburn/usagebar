import XCTest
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
}
