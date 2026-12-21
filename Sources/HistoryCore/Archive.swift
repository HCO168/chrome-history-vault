import Darwin
import Foundation

public struct Visit: Identifiable, Sendable {
    public let id: Int64
    public let profile: String
    public let address: String
    public let title: String
    public let chromeTime: Int64

    public var date: Date {
        Date(timeIntervalSince1970: Double(chromeTime) / 1_000_000 - 11_644_473_600)
    }

    public var webURL: URL? {
        guard let url = URL(string: address),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host != nil else { return nil }
        return url
    }
}

public struct ArchivePage: Sendable {
    public let visits: [Visit]
    public let total: Int
    public let matching: Int
    public let profiles: [String]
}

struct FileStamp: Equatable, Sendable {
    let size: Int64
    let modified: Date?
}

public struct CaptureReport: Sendable {
    public let time: Date
    public let profiles: [String]
    public let added: Int
    public let warnings: [String]
    /// 按设置暂停归档、本次跳过的用户资料目录名。
    public var skipped: [String] = []
}

/// 一个 Chrome 用户资料：可能仍在 Chrome 中，也可能只剩归档里的记录。
public struct ChromeProfile: Identifiable, Hashable, Sendable {
    /// Chrome 数据目录下的文件夹名，例如 Default、Profile 9。归档以它区分用户。
    public let id: String
    /// Chrome 里显示的用户名称。
    public let name: String
    /// 登录的 Google 账号邮箱，没有登录时为空。
    public let email: String
    /// Chrome 数据目录里是否还有这个用户的历史数据库。
    public let inChrome: Bool
    /// 归档中已有的访问记录条数。
    public let archived: Int

    public var displayName: String { name.isEmpty || name == id ? id : name }
}

public actor Archive {
    public nonisolated let directory: URL
    private let chromeDirectory: URL
    private let files = FileManager.default
    private var connection: Database?
    private var importedStamps: [String: [FileStamp]] = [:]
    private var cleanedStaging = false

    public init(directory: URL, chromeDirectory: URL) {
        self.directory = directory
        self.chromeDirectory = chromeDirectory
    }

    private var archiveFile: URL { directory.appendingPathComponent("Archive.sqlite") }

    private func database() throws -> Database {
        if let connection { return connection }
        try privateDirectory(directory)
        let db = try Database(archiveFile)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archiveFile.path)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS archive (
                id INTEGER PRIMARY KEY, profile TEXT NOT NULL, visit_id INTEGER NOT NULL,
                visit_time INTEGER NOT NULL, url TEXT NOT NULL, title TEXT NOT NULL,
                UNIQUE(profile, visit_id, visit_time, url)
            );
            CREATE INDEX IF NOT EXISTS archive_time ON archive(visit_time DESC, id DESC);
            CREATE INDEX IF NOT EXISTS archive_profile_time ON archive(profile, visit_time DESC, id DESC);
            """)
        connection = db
        return db
    }

    /// - Parameter skipping: 暂停归档的用户资料目录名。新出现的用户资料不在其中，默认会归档。
    public func capture(now: Date = .now, skipping: Set<String> = []) throws -> CaptureReport {
        let db = try database()
        if !cleanedStaging {
            try? files.removeItem(at: stagingRoot)
            cleanedStaging = true
        }
        let candidates: [URL]
        do {
            candidates = try files.contentsOfDirectory(
                at: chromeDirectory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        } catch {
            let reason = (error as NSError).code == NSFileNoSuchFileError
                || (error as NSError).code == NSFileReadNoSuchFileError
                ? "未找到 Chrome 用户资料。请安装 Chrome 并至少访问一个网页。"
                : "无法读取 Chrome 用户资料。请检查 macOS 文件访问权限后重试。"
            return CaptureReport(time: now, profiles: [], added: 0, warnings: [reason])
        }

        var imported: [String] = []
        var skipped: [String] = []
        var warnings: [String] = []
        var added = 0
        var found = false
        let day = ISO8601DateFormatter()
        day.formatOptions = [.withFullDate]
        let snapshots = directory.appendingPathComponent("Snapshots/\(day.string(from: now))")
        for candidate in candidates {
            let profile = candidate.lastPathComponent
            let source = candidate.appendingPathComponent("History")
            do {
                let info = try candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard info.isDirectory == true, info.isSymbolicLink != true else { continue }
                let sourceInfo = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard sourceInfo.isRegularFile == true, sourceInfo.isSymbolicLink != true else { continue }
            } catch {
                let code = (error as NSError).code
                if code == NSFileNoSuchFileError || code == NSFileReadNoSuchFileError { continue }
                found = true
                warnings.append("\(profile)：无法访问 Chrome 历史数据库")
                continue
            }
            found = true
            if skipping.contains(profile) {
                skipped.append(profile)
                continue
            }
            let target = snapshots.appendingPathComponent("Chrome").appendingPathComponent(profile)
                .appendingPathComponent("History.sqlite")
            let stamp = fileStamp(of: source)
            if stamp == importedStamps[profile], files.fileExists(atPath: target.path) {
                imported.append(profile)
                continue
            }
            // Chrome 运行时以独占锁打开 History，直接读取会报 database is locked。
            // 先把数据库文件复制到私有暂存目录，再从副本读取。
            let staging: URL
            let copy: URL
            do {
                staging = try makeStagingDirectory()
                copy = try stageCopy(of: source, in: staging)
            } catch {
                warnings.append("\(profile)：归档失败（\(error.localizedDescription)）")
                continue
            }
            defer { try? files.removeItem(at: staging) }
            do {
                added += try importProfile(profile, from: copy, into: db)
                imported.append(profile)
                importedStamps[profile] = stamp
            } catch {
                warnings.append("\(profile)：归档失败（\(error.localizedDescription)）")
                continue
            }
            do {
                if !files.fileExists(atPath: target.path) {
                    try snapshot(Database(copy), to: target)
                }
            } catch {
                warnings.append("\(profile)：原始快照失败（\(error.localizedDescription)）")
            }
        }
        if !imported.isEmpty {
            let destination = snapshots.appendingPathComponent("Archive.sqlite")
            if !files.fileExists(atPath: destination.path) {
                do { try snapshot(db, to: destination) }
                catch { warnings.append("归档快照失败（\(error.localizedDescription)）") }
            }
        }
        if !found { warnings.append("未发现有历史记录的 Chrome 用户资料。请先用 Chrome 访问网页。") }
        return CaptureReport(time: now, profiles: imported, added: added, warnings: warnings, skipped: skipped)
    }

    /// 列出 Chrome 中有历史数据库的用户资料，以及只剩归档记录的用户资料。
    public func profiles() throws -> [ChromeProfile] {
        let db = try database()
        var archived: [String: Int] = [:]
        let counts = try db.prepare("SELECT profile, count(*) FROM archive GROUP BY profile")
        while try counts.step() { archived[counts.text(0)] = Int(counts.integer(1)) }

        let info = chromeProfileInfo()
        var present: Set<String> = []
        let entries = (try? files.contentsOfDirectory(
            at: chromeDirectory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles])) ?? []
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
            let history = entry.appendingPathComponent("History")
            guard (try? history.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            present.insert(entry.lastPathComponent)
        }
        return present.union(archived.keys).map { id in
            let details = info[id]
            let name = details?.name ?? (id == "Guest Profile" ? "访客" : id)
            return ChromeProfile(id: id, name: name, email: details?.email ?? "",
                                 inChrome: present.contains(id), archived: archived[id] ?? 0)
        }
        .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    /// 从 Chrome 的 Local State 读取各用户资料的显示名称和登录邮箱。
    private func chromeProfileInfo() -> [String: (name: String, email: String)] {
        let file = chromeDirectory.appendingPathComponent("Local State")
        guard let data = try? Data(contentsOf: file),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = root["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: Any] else { return [:] }
        var result: [String: (name: String, email: String)] = [:]
        for (id, value) in cache {
            guard let entry = value as? [String: Any] else { continue }
            let name = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let email = (entry["user_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            result[id] = (name, email)
        }
        return result
    }

    private func importProfile(_ profile: String, from source: URL, into db: Database) throws -> Int {
        let attach = try db.prepare("ATTACH DATABASE ? AS chrome")
        try attach.bind(source.path, 1)
        try attach.step()
        let change: Int
        do {
            let insert = try db.prepare("""
                INSERT INTO archive (profile, visit_id, visit_time, url, title)
                SELECT ?, visits.id, visits.visit_time, urls.url, coalesce(urls.title, '')
                FROM chrome.visits JOIN chrome.urls ON urls.id = visits.url
                WHERE urls.url IS NOT NULL AND visits.visit_time IS NOT NULL
                ON CONFLICT (profile, visit_id, visit_time, url) DO NOTHING
                """)
            try insert.bind(profile, 1)
            try insert.step()
            change = db.changes
        } catch {
            try db.execute("DETACH DATABASE chrome")
            throw error
        }
        try db.execute("DETACH DATABASE chrome")
        return change
    }

    public func page(query: String = "", profile: String? = nil, offset: Int = 0, limit: Int = 100) throws -> ArchivePage {
        let db = try database()
        let filters = try db.prepare("SELECT DISTINCT profile FROM archive ORDER BY profile COLLATE NOCASE")
        var profiles: [String] = []
        while try filters.step() { profiles.append(filters.text(0)) }

        let total = try db.prepare("SELECT count(*) FROM archive")
        try total.step()
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let conditions = [
            profile.map { _ in "profile = ?" },
            term.isEmpty ? nil : "(instr(lower(title), lower(?)) > 0 OR instr(lower(url), lower(?)) > 0)"
        ].compactMap { $0 }
        let predicate = conditions.isEmpty ? "" : " WHERE " + conditions.joined(separator: " AND ")
        let parameters = [profile, term.isEmpty ? nil : term, term.isEmpty ? nil : term].compactMap { $0 }
        let count = try db.prepare("SELECT count(*) FROM archive" + predicate)
        let rows = try db.prepare("""
            SELECT id, profile, url, title, visit_time FROM archive\(predicate)
            ORDER BY visit_time DESC, id DESC LIMIT ? OFFSET ?
            """)
        for (index, value) in parameters.enumerated() {
            try count.bind(value, Int32(index + 1))
            try rows.bind(value, Int32(index + 1))
        }
        try count.step()
        try rows.bind(limit, Int32(parameters.count + 1))
        try rows.bind(offset, Int32(parameters.count + 2))
        var visits: [Visit] = []
        while try rows.step() { visits.append(visit(from: rows)) }
        return ArchivePage(visits: visits, total: Int(total.integer(0)), matching: Int(count.integer(0)), profiles: profiles)
    }

    public func exportCSV(to destination: URL) throws {
        guard destination.pathExtension.lowercased() == "csv" else {
            throw DatabaseError(message: "请选择扩展名为 .csv 的文件")
        }
        let db = try database()
        let rows = try db.prepare("SELECT id, profile, url, title, visit_time FROM archive ORDER BY visit_time DESC, id DESC")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let temporary = temporaryFile(beside: destination)
        defer { try? files.removeItem(at: temporary) }
        try makePrivateFile(temporary)
        let output = try FileHandle(forWritingTo: temporary)
        defer { try? output.close() }
        var buffer = "\u{FEFF}Profile,URL,Title,Visit Time (UTC)\r\n"
        while try rows.step() {
            let visit = visit(from: rows)
            let remainder = visit.chromeTime % 1_000_000
            let micros = (remainder + 1_000_000) % 1_000_000
            let seconds = visit.chromeTime / 1_000_000 - 11_644_473_600 - (remainder < 0 ? 1 : 0)
            let base = formatter.string(from: Date(timeIntervalSince1970: Double(seconds)))
            let timestamp = base + String(format: ".%06lldZ", micros)
            buffer += [visit.profile, visit.address, visit.title, timestamp].map(csvField).joined(separator: ",") + "\r\n"
            if buffer.utf8.count >= 65_536 {
                try output.write(contentsOf: Data(buffer.utf8))
                buffer.removeAll(keepingCapacity: true)
            }
        }
        try output.write(contentsOf: Data(buffer.utf8))
        try output.synchronize()
        try output.close()
        guard rename(temporary.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func csvField(_ field: String) -> String {
        let active = field.drop(while: { $0.isWhitespace || $0.isNewline }).first
        let needsEscape = active.map { "=+-@＝＋－＠".contains($0) } == true
            || field.first.map { "\t\r\n".contains($0) } == true
        let safe = (needsEscape ? "'" : "") + field
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private func visit(from row: Statement) -> Visit {
        Visit(id: row.integer(0), profile: row.text(1), address: row.text(2), title: row.text(3), chromeTime: row.integer(4))
    }

    private func privateDirectory(_ url: URL) throws {
        try files.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private func temporaryFile(beside destination: URL) -> URL {
        destination.deletingLastPathComponent().appendingPathComponent(".history-vault-\(UUID().uuidString)")
    }

    private func makePrivateFile(_ url: URL) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        close(descriptor)
    }

    private var stagingRoot: URL { directory.appendingPathComponent(".staging", isDirectory: true) }

    private func makeStagingDirectory() throws -> URL {
        let staging = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try privateDirectory(stagingRoot)
        try privateDirectory(staging)
        return staging
    }

    /// 记录 History 及其日志文件的大小和修改时间，用来判断复制期间 Chrome 是否写入过。
    private func fileStamp(of source: URL) -> [FileStamp] {
        Self.companions.map { suffix in
            let path = source.path + suffix
            guard let info = try? files.attributesOfItem(atPath: path) else { return FileStamp(size: -1, modified: nil) }
            return FileStamp(size: (info[.size] as? NSNumber)?.int64Value ?? -1, modified: info[.modificationDate] as? Date)
        }
    }

    private static let companions = ["", "-journal", "-wal"]

    private func stageCopy(of source: URL, in staging: URL) throws -> URL {
        let copy = staging.appendingPathComponent("History")
        var lastError: Error?
        for attempt in 0..<5 {
            if attempt > 0 { usleep(useconds_t(200_000 * attempt)) }
            let before = fileStamp(of: source)
            for suffix in Self.companions {
                let from = URL(fileURLWithPath: source.path + suffix)
                let to = URL(fileURLWithPath: copy.path + suffix)
                try? files.removeItem(at: to)
                if files.fileExists(atPath: from.path) { try files.copyItem(at: from, to: to) }
            }
            try? files.removeItem(at: URL(fileURLWithPath: copy.path + "-shm"))
            guard fileStamp(of: source) == before else {
                lastError = DatabaseError(message: "Chrome 正在写入历史数据库，稍后会重试")
                continue
            }
            do {
                // 打开副本时 SQLite 会回放或回滚复制过来的日志，得到一致的数据。
                let check = try Database(copy).prepare("PRAGMA quick_check")
                guard try check.step(), check.text(0) == "ok" else {
                    throw DatabaseError(message: "历史数据库副本校验未通过，稍后会重试")
                }
                return copy
            } catch {
                lastError = error
            }
        }
        throw lastError ?? DatabaseError(message: "无法复制 Chrome 历史数据库")
    }

    private func snapshot(_ source: Database, to destination: URL) throws {
        try privateDirectory(destination.deletingLastPathComponent())
        let temporary = temporaryFile(beside: destination)
        defer { try? files.removeItem(at: temporary) }
        try makePrivateFile(temporary)
        try source.backup(to: Database(temporary))
        try files.moveItem(at: temporary, to: destination)
    }
}
