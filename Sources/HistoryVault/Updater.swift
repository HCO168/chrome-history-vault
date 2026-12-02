import AppKit
import CryptoKit
import Foundation
import HistoryCore

struct UpdateError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 从 GitHub Releases 检查、下载并安装新版本。
///
/// 仓库是公开的时候直接匿名访问；是私有仓库时，借用本机 `gh` 命令行已登录的凭据。
@MainActor
final class Updater: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(String)
        case installing(String)
        case failed(String)
    }

    static let repository = "HCO168/chrome-history-vault"
    private static let checkInterval: TimeInterval = 24 * 60 * 60

    @Published private(set) var state: State = .idle
    @Published private(set) var release: Release?
    @Published var automatic: Bool {
        didSet { defaults.set(automatic, forKey: "automaticUpdateCheck") }
    }

    let currentVersion: String
    private let defaults = UserDefaults.standard
    private var scheduler: Task<Void, Never>?

    init() {
        currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        automatic = defaults.object(forKey: "automaticUpdateCheck") as? Bool ?? true
    }

    var busy: Bool {
        switch state {
        case .checking, .installing: return true
        default: return false
        }
    }

    /// 窗口首次出现时调用。命令行参数 --install-update 会立即检查并安装新版本，便于脚本化更新。
    func launch() async {
        guard scheduler == nil else { return }
        startSchedule()
        if CommandLine.arguments.contains("--install-update") {
            await check(userInitiated: true)
            if case .available = state { await install() }
        }
    }

    /// 启动后稍等片刻检查一次，之后每小时看一次是否距上次检查已满 24 小时。
    private func startSchedule() {
        scheduler = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            while !Task.isCancelled {
                guard let self else { return }
                let last = self.defaults.double(forKey: "lastUpdateCheck")
                let due = Date().timeIntervalSince1970 - last >= Self.checkInterval
                if self.automatic, due { await self.check(userInitiated: false) }
                do { try await Task.sleep(for: .seconds(60 * 60)) } catch { return }
            }
        }
    }

    func check(userInitiated: Bool) async {
        guard !busy else { return }
        state = .checking
        do {
            let latest = try await fetchLatest()
            defaults.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")
            release = latest
            if let current = AppVersion(currentVersion), latest.version > current {
                state = .available(latest.version.description)
            } else {
                state = .upToDate
            }
        } catch {
            // 自动检查失败时不打扰，手动检查才显示原因。
            state = userInitiated ? .failed(error.localizedDescription) : .idle
        }
    }

    func install() async {
        guard let release, !busy else { return }
        let version = release.version.description
        state = .installing(version)
        do {
            try await performInstall(release)
        } catch {
            state = .failed("更新到 \(version) 失败。\(error.localizedDescription)")
        }
    }

    func dismissMessage() {
        if case .failed = state { state = .idle }
        if case .upToDate = state { state = .idle }
    }

    // MARK: - GitHub

    private func fetchLatest() async throws -> Release {
        let url = URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!
        var (data, response) = try await request(url, accept: "application/vnd.github+json", token: nil)
        if [401, 403, 404].contains(response.statusCode), let token = await githubToken() {
            (data, response) = try await request(url, accept: "application/vnd.github+json", token: token)
        }
        switch response.statusCode {
        case 200: return try Release.parse(data)
        case 404, 401:
            throw UpdateError(message: "无法访问 GitHub 上的发布版本。仓库是私有的时候，需要本机安装 gh 并执行 gh auth login。")
        default:
            throw UpdateError(message: "GitHub 返回 HTTP \(response.statusCode)")
        }
    }

    private func download(_ asset: Release.Asset, to destination: URL) async throws {
        let token = await githubToken()
        var request = URLRequest(url: asset.apiURL)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue("ChromeHistoryVault/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (file, response) = try await URLSession.shared.download(for: request, delegate: RedirectGuard())
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw UpdateError(message: "下载 \(asset.name) 失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: file, to: destination)
    }

    private func request(_ url: URL, accept: String, token: String?) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("ChromeHistoryVault/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UpdateError(message: "GitHub 没有返回有效响应") }
        return (data, http)
    }

    /// 读取本机 gh 命令行已登录的令牌；没有安装或没有登录时返回 nil。
    private func githubToken() async -> String? {
        let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
        guard let gh = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        return await Task.detached {
            guard let output = try? Self.run(gh, ["auth", "token", "--hostname", "github.com"]) else { return nil }
            let token = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return token.isEmpty ? nil : token
        }.value
    }

    // MARK: - 安装

    private func performInstall(_ release: Release) async throws {
        let target = Bundle.main.bundleURL
        if target.path.contains("/AppTranslocation/") {
            throw UpdateError(message: "App 正在隔离位置运行。请先把它拖到「应用程序」文件夹再更新。")
        }
        let parent = target.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw UpdateError(message: "没有权限写入 \(parent.path)。")
        }

        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChromeHistoryVault-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var handedOff = false
        defer { if !handedOff { try? FileManager.default.removeItem(at: work) } }

        let zip = work.appendingPathComponent(release.archive.name)
        try await download(release.archive, to: zip)
        if let checksum = release.checksum {
            let sums = work.appendingPathComponent(checksum.name)
            try await download(checksum, to: sums)
            let text = try String(contentsOf: sums, encoding: .utf8)
            guard let expected = Release.checksum(from: text, for: release.archive.name) else {
                throw UpdateError(message: "校验文件格式不正确")
            }
            let actual = try await Task.detached { try Self.sha256(of: zip) }.value
            guard actual == expected else { throw UpdateError(message: "安装包校验失败，已放弃更新") }
        }

        let expanded = work.appendingPathComponent("expanded", isDirectory: true)
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        let version = release.version
        let app = try await Task.detached { () throws -> URL in
            try Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, expanded.path])
            guard let app = try FileManager.default.contentsOfDirectory(at: expanded, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "app" }),
                  let bundle = Bundle(url: app) else {
                throw UpdateError(message: "安装包里没有 App")
            }
            guard bundle.bundleIdentifier == bundleID else { throw UpdateError(message: "安装包不是 Chrome 历史归档") }
            let bundled = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            guard AppVersion(bundled) == version else {
                throw UpdateError(message: "安装包版本 \(bundled) 与发布版本 \(version) 不一致")
            }
            try Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
            _ = try? Self.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
            return app
        }.value

        // 退出后由脚本替换 App 并重新打开；替换失败时恢复旧版本。
        let script = work.appendingPathComponent("install.sh")
        try Self.installScript.write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), app.path, target.path, work.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        handedOff = true
        NSApp.terminate(nil)
    }

    private static let installScript = """
        #!/bin/bash
        set -u
        pid="$1"; new="$2"; target="$3"; work="$4"
        for _ in $(seq 1 300); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
        if kill -0 "$pid" 2>/dev/null; then rm -rf "$work"; exit 1; fi
        previous="$work/previous.app"
        if mv "$target" "$previous"; then
            if ! mv "$new" "$target"; then
                rm -rf "$target"
                mv "$previous" "$target"
            fi
        fi
        open "$target"
        sleep 2
        rm -rf "$work"
        """

    @discardableResult
    nonisolated private static func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError(message: "\((executable as NSString).lastPathComponent) 执行失败（\(process.terminationStatus)）")
        }
        return String(decoding: data, as: UTF8.self)
    }

    nonisolated private static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// GitHub 把下载重定向到对象存储时，不能把 GitHub 令牌带过去。
private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var next = request
        if request.url?.host != task.originalRequest?.url?.host {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(next)
    }
}
