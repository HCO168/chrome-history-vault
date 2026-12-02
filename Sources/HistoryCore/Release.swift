import Foundation

/// 形如 1.2.3 或 v1.2.3 的版本号，缺省的部分按 0 处理。
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    public let parts: [Int]

    public init?(_ text: String) {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.first == "v" || value.first == "V" { value.removeFirst() }
        let pieces = value.split(separator: ".", omittingEmptySubsequences: false)
        guard !pieces.isEmpty, pieces.count <= 4 else { return nil }
        var numbers: [Int] = []
        for piece in pieces {
            guard !piece.isEmpty, piece.allSatisfy(\.isASCII), let number = Int(piece), number >= 0 else { return nil }
            numbers.append(number)
        }
        parts = numbers
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.parts.count, rhs.parts.count)
        for index in 0..<count {
            let left = index < lhs.parts.count ? lhs.parts[index] : 0
            let right = index < rhs.parts.count ? rhs.parts[index] : 0
            if left != right { return left < right }
        }
        return false
    }

    public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { !(lhs < rhs) && !(rhs < lhs) }
}

/// GitHub Releases API 返回的最新版本信息中本 App 需要的部分。
public struct Release: Sendable {
    public struct Asset: Sendable {
        public let name: String
        public let apiURL: URL
        public let size: Int
    }

    public let version: AppVersion
    public let tag: String
    public let notes: String
    public let page: URL?
    public let archive: Asset
    public let checksum: Asset?

    public static func parse(_ data: Data) throws -> Release {
        struct Payload: Decodable {
            struct Item: Decodable {
                let name: String
                let url: URL
                let size: Int
            }
            let tag_name: String
            let body: String?
            let html_url: URL?
            let draft: Bool?
            let prerelease: Bool?
            let assets: [Item]
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard payload.draft != true, payload.prerelease != true else {
            throw DatabaseError(message: "最新发布是草稿或预发布版本")
        }
        guard let version = AppVersion(payload.tag_name) else {
            throw DatabaseError(message: "无法识别发布版本号 \(payload.tag_name)")
        }
        let assets = payload.assets.map { Asset(name: $0.name, apiURL: $0.url, size: $0.size) }
        guard let archive = assets.first(where: { $0.name.hasSuffix("-macOS-universal.zip") }) else {
            throw DatabaseError(message: "发布 \(payload.tag_name) 中没有 macOS 安装包")
        }
        let checksum = assets.first { $0.name == archive.name + ".sha256" }
        return Release(version: version, tag: payload.tag_name, notes: payload.body ?? "",
                       page: payload.html_url, archive: archive, checksum: checksum)
    }

    /// 从 `shasum -a 256` 的输出中取出指定文件的十六进制摘要。
    public static func checksum(from text: String, for name: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard fields.count == 2 else { continue }
            let file = fields[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            let digest = fields[0].lowercased()
            if file == name, digest.count == 64, digest.allSatisfy(\.isHexDigit) { return digest }
        }
        return nil
    }
}
