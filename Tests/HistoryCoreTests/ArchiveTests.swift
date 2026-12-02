import Foundation
import XCTest
@testable import HistoryCore

final class ArchiveTests: XCTestCase {
    private var root: URL!
    private var chrome: URL!
    private var output: URL!
    private var archive: Archive!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        chrome = root.appendingPathComponent("Chrome & 资料 #1", isDirectory: true)
        output = root.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: chrome, withIntermediateDirectories: true)
        archive = Archive(directory: output, chromeDirectory: chrome)
    }

    override func tearDownWithError() throws {
        archive = nil
        try FileManager.default.removeItem(at: root)
    }

    private func profile(_ name: String, title: String = "示例网站") throws -> Database {
        let directory = chrome.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let db = try Database(directory.appendingPathComponent("History"))
        try db.execute("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT);
            CREATE TABLE visits (id INTEGER PRIMARY KEY, url INTEGER, visit_time INTEGER);
            INSERT INTO visits VALUES (5, 1, 11644473600123456);
            """)
        let row = try db.prepare("INSERT INTO urls VALUES (1, 'https://example.org/path', ?)")
        try row.bind(title, 1)
        try row.step()
        return db
    }

    func testCapturesLiveWALAndKeepsHistoryAfterChromeRemovesIt() async throws {
        let first = try profile("Default")
        let second = try profile("Profile 7")
        try first.execute("INSERT INTO visits VALUES (6, 1, 11644473602123456)")
        let date = Date(timeIntervalSince1970: 86_400)
        let initial = try await archive.capture(now: date)
        XCTAssertEqual(initial.added, 3)
        XCTAssertEqual(Set(initial.profiles), ["Default", "Profile 7"])
        XCTAssertTrue(initial.warnings.isEmpty, "\(initial.warnings)")

        let again = try await archive.capture(now: date)
        XCTAssertEqual(again.added, 0)
        try first.execute("DELETE FROM visits; INSERT INTO visits VALUES (5, 1, 11644473601123456)")
        let next = try await archive.capture(now: date.addingTimeInterval(86_400))
        XCTAssertEqual(next.added, 1)
        XCTAssertTrue(next.warnings.isEmpty, "\(next.warnings)")

        let results = try await archive.page(query: "EXAMPLE.ORG", profile: "Default", offset: 1, limit: 1)
        XCTAssertEqual(results.total, 4)
        XCTAssertEqual(results.matching, 3)
        XCTAssertEqual(results.visits.first?.chromeTime, 11644473601123456)
        XCTAssertEqual(results.visits.first?.profile, "Default")

        let snapshot = try Database(output.appendingPathComponent("Snapshots/1970-01-02/Chrome/Default/History.sqlite"), readOnly: true)
        let visits = try snapshot.prepare("SELECT count(*) FROM visits")
        try visits.step()
        XCTAssertEqual(visits.integer(0), 2)
        let archiveSnapshot = try Database(output.appendingPathComponent("Snapshots/1970-01-03/Archive.sqlite"), readOnly: true)
        let archivedVisits = try archiveSnapshot.prepare("SELECT count(*) FROM archive")
        try archivedVisits.step()
        XCTAssertEqual(archivedVisits.integer(0), 4)
        withExtendedLifetime(second) {}
    }

    /// Chrome 运行时用独占锁打开 History，其他连接直接读取会得到 database is locked。
    func testCapturesProfileLockedExclusivelyByChrome() async throws {
        let directory = chrome.appendingPathComponent("Default", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appendingPathComponent("History")
        let chromeConnection = try Database(source)
        try chromeConnection.execute("""
            PRAGMA locking_mode=EXCLUSIVE;
            CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT);
            CREATE TABLE visits (id INTEGER PRIMARY KEY, url INTEGER, visit_time INTEGER);
            INSERT INTO urls VALUES (1, 'https://example.org/locked', '锁定');
            INSERT INTO visits VALUES (1, 1, 13300000000000000);
            INSERT INTO visits VALUES (2, 1, 13300000001000000);
            """)
        XCTAssertThrowsError(try Database(source, readOnly: true).prepare("SELECT count(*) FROM visits").step())

        let report = try await archive.capture()
        XCTAssertTrue(report.warnings.isEmpty, "\(report.warnings)")
        XCTAssertEqual(report.added, 2)
        XCTAssertEqual(report.profiles, ["Default"])

        try chromeConnection.execute("INSERT INTO visits VALUES (3, 1, 13300000002000000)")
        let next = try await archive.capture()
        XCTAssertEqual(next.added, 1)
        let unchanged = try await archive.capture()
        XCTAssertEqual(unchanged.added, 0)
        XCTAssertEqual(unchanged.profiles, ["Default"])
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: output.appendingPathComponent(".staging").path)
        XCTAssertTrue(leftovers.isEmpty, "\(leftovers)")
        withExtendedLifetime(chromeConnection) {}
    }

    func testReportsBrokenProfileAndRetriesWithoutLosingGoodData() async throws {
        _ = try profile("Default")
        let directory = chrome.appendingPathComponent("Broken")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let broken = directory.appendingPathComponent("History")
        try Data("invalid".utf8).write(to: broken)
        let report = try await archive.capture()
        XCTAssertEqual(report.added, 1)
        XCTAssertEqual(report.warnings.count, 1)
        let previous = try await archive.page()
        XCTAssertEqual(previous.total, 1)

        try FileManager.default.removeItem(at: broken)
        _ = try profile("Broken")
        let retried = try await archive.capture()
        XCTAssertTrue(retried.warnings.isEmpty)
        XCTAssertEqual(retried.added, 1)
    }

    func testCSVPreservesUTCMicrosecondsAndEscapesFormulas() async throws {
        _ = try profile("Default", title: " =HYPERLINK(\"test\")\n中文")
        _ = try await archive.capture()
        let destination = root.appendingPathComponent("archive.csv")
        try await archive.exportCSV(to: destination)
        let csv = try String(contentsOf: destination, encoding: .utf8)
        XCTAssertTrue(csv.contains("Profile,URL,Title,Visit Time (UTC)\r\n"))
        XCTAssertTrue(csv.contains("\"' =HYPERLINK(\"\"test\"\")\n中文\""))
        XCTAssertTrue(csv.contains("\"1970-01-01T00:00:00.123456Z\""))
        let permissions = try FileManager.default.attributesOfItem(atPath: destination.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
    }

    func testNoHistoryDisplaysWarning() async throws {
        let report = try await archive.capture()
        XCTAssertEqual(report.added, 0)
        XCTAssertTrue(report.profiles.isEmpty)
        XCTAssertEqual(report.warnings.count, 1)
    }
}
