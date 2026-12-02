import Foundation
import XCTest
@testable import HistoryCore

final class ReleaseTests: XCTestCase {
    func testComparesVersions() throws {
        XCTAssertLessThan(try XCTUnwrap(AppVersion("1.0.0")), try XCTUnwrap(AppVersion("v1.1.0")))
        XCTAssertLessThan(try XCTUnwrap(AppVersion("1.9")), try XCTUnwrap(AppVersion("1.10")))
        XCTAssertEqual(try XCTUnwrap(AppVersion("1.1")), try XCTUnwrap(AppVersion("1.1.0")))
        XCTAssertFalse(try XCTUnwrap(AppVersion("2.0.0")) < XCTUnwrap(AppVersion("1.99.99")))
        XCTAssertNil(AppVersion("1.0-beta"))
        XCTAssertNil(AppVersion(""))
        XCTAssertNil(AppVersion("1..0"))
    }

    func testParsesLatestReleaseAssets() throws {
        let json = """
            {"tag_name":"v1.1.0","body":"修复","html_url":"https://github.com/HCO168/chrome-history-vault/releases/tag/v1.1.0",
             "draft":false,"prerelease":false,"assets":[
               {"name":"ChromeHistoryVault-1.1.0-macOS-universal.zip.sha256","url":"https://api.github.com/a/2","size":111},
               {"name":"ChromeHistoryVault-1.1.0-macOS-universal.zip","url":"https://api.github.com/a/1","size":1000}]}
            """
        let release = try Release.parse(Data(json.utf8))
        XCTAssertEqual(release.version.description, "1.1.0")
        XCTAssertEqual(release.archive.apiURL.absoluteString, "https://api.github.com/a/1")
        XCTAssertEqual(release.checksum?.name, "ChromeHistoryVault-1.1.0-macOS-universal.zip.sha256")
    }

    func testRejectsReleaseWithoutInstaller() {
        let json = #"{"tag_name":"v1.1.0","assets":[]}"#
        XCTAssertThrowsError(try Release.parse(Data(json.utf8)))
        let prerelease = #"{"tag_name":"v1.2.0","prerelease":true,"assets":[]}"#
        XCTAssertThrowsError(try Release.parse(Data(prerelease.utf8)))
    }

    func testReadsShasumOutput() {
        let digest = String(repeating: "ab", count: 32)
        let text = "\(digest)  ChromeHistoryVault-1.1.0-macOS-universal.zip\n"
        XCTAssertEqual(Release.checksum(from: text, for: "ChromeHistoryVault-1.1.0-macOS-universal.zip"), digest)
        XCTAssertNil(Release.checksum(from: text, for: "other.zip"))
        XCTAssertNil(Release.checksum(from: "short  ChromeHistoryVault.zip", for: "ChromeHistoryVault.zip"))
    }
}
