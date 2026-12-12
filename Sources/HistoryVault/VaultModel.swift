import AppKit
import HistoryCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class VaultModel: ObservableObject {
    @Published private(set) var automatic = false
    @Published private(set) var hasStarted = false
    @Published private(set) var report: CaptureReport?
    @Published private(set) var page: ArchivePage?
    @Published private(set) var busy = false
    @Published private(set) var exporting = false
    @Published private(set) var loginStatus = SMAppService.mainApp.status
    @Published private(set) var operationError: String?
    @Published private(set) var captureError: String?
    @Published private(set) var exportMessage: String?
    @Published var query = ""
    @Published var profile = ""
    @Published private(set) var offset = 0
    /// Chrome 中的用户资料和只剩归档记录的用户资料。
    @Published private(set) var profiles: [ChromeProfile] = []
    /// 暂停归档的用户资料目录名。存的是排除名单，这样 Chrome 里新出现的用户默认会归档。
    @Published private(set) var skippedProfiles: Set<String>

    let pageSize = 100
    let archive: Archive
    private let defaults = UserDefaults.standard
    private var scheduler: Task<Void, Never>?
    private var refresh: Task<Void, Never>?

    init() {
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        archive = Archive(
            directory: library.appendingPathComponent("Chrome History Vault", isDirectory: true),
            chromeDirectory: library.appendingPathComponent("Google/Chrome", isDirectory: true)
        )
        skippedProfiles = Set(defaults.stringArray(forKey: "skippedProfiles") ?? [])
        hasStarted = defaults.bool(forKey: "hasStarted")
        automatic = defaults.bool(forKey: "automatic")
        loadProfiles()
        if hasStarted { reload(reset: true) }
        if automatic { schedule() }
    }

    func start() {
        hasStarted = true
        defaults.set(true, forKey: "hasStarted")
        setAutomatic(true)
    }

    func setAutomatic(_ enabled: Bool) {
        automatic = enabled
        defaults.set(enabled, forKey: "automatic")
        scheduler?.cancel()
        scheduler = nil
        if enabled { schedule() }
    }

    private func schedule() {
        scheduler = Task { [weak self] in
            while !Task.isCancelled {
                await self?.capture()
                do { try await Task.sleep(for: .seconds(900)) }
                catch { return }
            }
        }
    }

    func capture() async {
        guard hasStarted, !busy else { return }
        busy = true
        captureError = nil
        defer { busy = false }
        do {
            report = try await archive.capture(skipping: skippedProfiles)
            reload(reset: false)
            loadProfiles()
        } catch {
            captureError = "归档失败。\(error.localizedDescription)"
        }
    }

    func reload(reset: Bool, delay: Bool = false) {
        if reset { offset = 0 }
        refresh?.cancel()
        let requestedOffset = offset
        let requestedQuery = query
        let requestedProfile = profile.isEmpty ? nil : profile
        refresh = Task {
            do {
                if delay { try await Task.sleep(for: .milliseconds(250)) }
                let result = try await archive.page(query: requestedQuery, profile: requestedProfile,
                                                    offset: requestedOffset, limit: pageSize)
                guard !Task.isCancelled else { return }
                page = result
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                operationError = "无法读取归档。\(error.localizedDescription)"
            }
        }
    }

    func loadProfiles() {
        Task {
            do { profiles = try await archive.profiles() }
            catch { operationError = "无法读取 Chrome 用户资料。\(error.localizedDescription)" }
        }
    }

    func isArchiving(_ profile: String) -> Bool { !skippedProfiles.contains(profile) }

    /// 开启或暂停某个用户的归档。重新开启时立即归档一次，补上暂停期间 Chrome 仍保留的记录。
    func setArchiving(_ profile: String, _ enabled: Bool) {
        setArchiving([profile], enabled)
    }

    func setArchiving(_ list: [String], _ enabled: Bool) {
        let before = skippedProfiles
        if enabled { skippedProfiles.subtract(list) } else { skippedProfiles.formUnion(list) }
        guard skippedProfiles != before else { return }
        defaults.set(skippedProfiles.sorted(), forKey: "skippedProfiles")
        if enabled, hasStarted { Task { await capture() } }
    }

    /// 归档中显示的用户名称，例如「UCI」；没有名称时用目录名。
    func profileName(_ id: String) -> String {
        profiles.first { $0.id == id }?.displayName ?? id
    }

    func navigate(by direction: Int) {
        offset = max(0, offset + direction * pageSize)
        reload(reset: false)
    }

    func chooseExport() {
        guard !exporting else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Chrome 历史归档.csv"
        panel.message = "导出本机归档中的全部访问记录。时间为 UTC。"
        exporting = true
        exportMessage = nil
        panel.begin { [weak self] response in
            Task { @MainActor in
                guard let self else { return }
                defer { self.exporting = false }
                guard response == .OK, let destination = panel.url else { return }
                do {
                    try await self.archive.exportCSV(to: destination)
                    self.exportMessage = "CSV 已导出"
                } catch {
                    self.operationError = "导出失败。\(error.localizedDescription)"
                }
            }
        }
    }

    func revealArchive() {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: archive.directory.path)
    }

    func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            operationError = "无法修改登录项。\(error.localizedDescription)"
        }
        updateLoginStatus()
    }

    func updateLoginStatus() { loginStatus = SMAppService.mainApp.status }
    func dismissError() { operationError = nil }
}
