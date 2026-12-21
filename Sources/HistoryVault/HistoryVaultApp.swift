import AppKit
import HistoryCore
import ServiceManagement
import SwiftUI

@main
struct HistoryVaultApp: App {
    @StateObject private var model = VaultModel()
    @StateObject private var updater = Updater()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Chrome 历史归档", id: "vault") {
            VaultView(model: model, updater: updater)
                .frame(minWidth: 760, minHeight: 545)
                .task { await updater.launch() }
        }
        .defaultSize(width: 1040, height: 700)

        MenuBarExtra("Chrome 历史归档", systemImage: "archivebox") {
            Button("打开归档") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "vault")
            }
            if model.hasStarted {
                Button("立即归档") { Task { await model.capture() } }
                    .disabled(model.busy)
                Button(model.automatic ? "暂停自动归档" : "恢复自动归档") {
                    model.setAutomatic(!model.automatic)
                }
            }
            Divider()
            Button("检查更新…") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "vault")
                Task { await updater.check(userInitiated: true) }
            }
            .disabled(updater.busy)
            Button("退出") { NSApp.terminate(nil) }
        }
    }
}

private struct VaultView: View {
    @ObservedObject var model: VaultModel
    @ObservedObject var updater: Updater
    @State private var startAtLogin = false
    @State private var choosingProfiles = false
    @Environment(\.controlActiveState) private var windowState

    var body: some View {
        Group {
            if model.hasStarted { workspace }
            else { introduction }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: windowState) { _ in model.updateLoginStatus() }
        .sheet(isPresented: $choosingProfiles) { ProfileSettings(model: model) }
        .alert("Chrome 历史归档", isPresented: Binding(
            get: { model.operationError != nil },
            set: { if !$0 { model.dismissError() } }
        )) {
            Button("好", role: .cancel) { model.dismissError() }
        } message: {
            Text(model.operationError ?? "")
        }
        .alert("检查更新", isPresented: Binding(
            get: { updateMessage != nil },
            set: { if !$0 { updater.dismissMessage() } }
        )) {
            Button("好", role: .cancel) { updater.dismissMessage() }
        } message: {
            Text(updateMessage ?? "")
        }
    }

    private var updateMessage: String? {
        switch updater.state {
        case .upToDate: return "当前版本 \(updater.currentVersion) 已是最新版本。"
        case .failed(let message): return message
        default: return nil
        }
    }

    @ViewBuilder private var updateBanner: some View {
        switch updater.state {
        case .available(let version):
            HStack(spacing: 10) {
                Label("新版本 \(version) 可用（当前 \(updater.currentVersion)）", systemImage: "arrow.down.circle")
                if let page = updater.release?.page {
                    Link("更新内容", destination: page)
                }
                Spacer()
                Button("更新并重新打开") { Task { await updater.install() } }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .font(.callout)
            .padding(10)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        case .installing(let version):
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("正在下载并安装 \(version)，完成后会自动重新打开…")
                Spacer()
            }
            .font(.callout)
            .padding(10)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        default:
            EmptyView()
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 22) {
            Image(systemName: "archivebox.fill")
                .font(.system(size: 33, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 62, height: 62)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 17))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text("Chrome 历史归档").font(.system(size: 36, weight: .bold))
                Text("把这台 Mac 上仍可读取的 Chrome 访问记录备份到本机。")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 13) {
                Label("自动识别各个 Chrome 用户资料", systemImage: "person.2")
                Label("首次导入后，每 15 分钟检查新增访问", systemImage: "clock")
                Label("支持搜索、CSV 导出和每日 SQLite 快照", systemImage: "externaldrive")
            }
            .font(.body)
            VStack(alignment: .leading, spacing: 12) {
                Toggle("登录这台 Mac 时自动启动", isOn: $startAtLogin)
                    .toggleStyle(.checkbox)
                Button("选择要归档的用户…") { model.loadProfiles(); choosingProfiles = true }
                    .buttonStyle(.link)
                Button("开始本机归档") {
                    model.start()
                    if startAtLogin { model.setLogin(true) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(48)
        .frame(maxWidth: 600, maxHeight: .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            header
            VStack(spacing: 13) {
                updateBanner
                if let warning = model.captureError {
                    warningBox([warning])
                } else if let warnings = model.report?.warnings, !warnings.isEmpty {
                    warningBox(warnings)
                }
                filters
                results
                pagination
            }
            .padding(24)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("访问记录").font(.system(size: 29, weight: .bold))
                    HStack(spacing: 6) {
                        Circle()
                            .fill(model.automatic ? Color.green : Color.secondary)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                        Text(model.automatic ? "自动归档 · 每 15 分钟" : "自动归档已暂停")
                        if let paused = pausedCount, paused > 0 {
                            Text("·").accessibilityHidden(true)
                            Button("\(paused) 个用户未归档") { model.loadProfiles(); choosingProfiles = true }
                                .buttonStyle(.link)
                        }
                        if let report = model.report {
                            Text("·").accessibilityHidden(true)
                            Text("上次检查 \(report.time.formatted(date: .abbreviated, time: .shortened)) · 新增 \(report.added.formatted()) 条")
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await model.capture() }
                } label: {
                    if model.busy {
                        ProgressView().controlSize(.small).accessibilityLabel("正在归档")
                    } else {
                        Label("立即归档", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy)
                Menu {
                    Button("导出全部 CSV…", action: model.chooseExport)
                        .disabled(model.exporting || model.page?.total == 0 || model.page == nil)
                    Button("在访达中打开归档文件夹", action: model.revealArchive)
                        .disabled(model.page == nil)
                    Button("选择归档的用户…") { model.loadProfiles(); choosingProfiles = true }
                    Divider()
                    Button(model.automatic ? "暂停自动归档" : "恢复自动归档") {
                        model.setAutomatic(!model.automatic)
                    }
                    Divider()
                    Button("检查更新…") { Task { await updater.check(userInitiated: true) } }
                        .disabled(updater.busy)
                    Toggle("自动检查更新", isOn: $updater.automatic)
                    Divider()
                    if model.loginStatus == .requiresApproval {
                        Button("在系统设置中批准登录项") { SMAppService.openSystemSettingsLoginItems() }
                    }
                    if model.loginStatus == .enabled || model.loginStatus == .requiresApproval {
                        Button("取消登录时启动") { model.setLogin(false) }
                    } else {
                        Button("登录时启动") { model.setLogin(true) }
                    }
                } label: {
                    Label("归档选项", systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                }
                .fixedSize()
                .accessibilityLabel("归档选项")
            }
            if let message = model.exportMessage {
                Label(message, systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 21)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }

    /// 仍在 Chrome 中、但被暂停归档的用户数。
    private var pausedCount: Int? {
        guard !model.profiles.isEmpty else { return nil }
        return model.profiles.filter { $0.inChrome && !model.isArchiving($0.id) }.count
    }

    private func warningBox(_ warnings: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                Label(warning, systemImage: "exclamationmark.circle")
            }
        }
        .font(.callout)
        .foregroundStyle(.primary)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
    }

    private var filters: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("搜索标题或网址", text: $model.query)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("搜索标题或网址")
                if !model.query.isEmpty {
                    Button {
                        model.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(8)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.secondary.opacity(0.24)))
            Picker("用户资料", selection: $model.profile) {
                Text("所有用户资料").tag("")
                ForEach(model.page?.profiles ?? [], id: \.self) { Text(model.profileName($0)).tag($0) }
            }
            .labelsHidden()
            .accessibilityLabel("用户资料")
            .fixedSize()
        }
        .onChange(of: model.query) { _ in model.reload(reset: true, delay: true) }
        .onChange(of: model.profile) { _ in model.reload(reset: true) }
    }

    @ViewBuilder private var results: some View {
        if let page = model.page {
            if page.visits.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: page.total == 0 ? "tray" : "magnifyingglass")
                        .font(.title).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(page.total == 0 ? "归档中还没有记录" : "没有匹配的访问记录").font(.headline)
                    if page.total > 0 {
                        Text("试试其他关键词或用户资料。").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(page.visits) { visit in
                    HStack(spacing: 14) {
                        Image(systemName: "globe")
                            .font(.system(size: 17))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 34, height: 34)
                            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(visit.title.isEmpty ? visit.address : visit.title)
                                .fontWeight(.medium)
                                .lineLimit(1)
                            Text(visit.address).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(visit.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.callout.monospacedDigit())
                            Text(model.profileName(visit.profile)).font(.caption).foregroundStyle(.secondary)
                        }
                        if let url = visit.webURL {
                            Button {
                                NSWorkspace.shared.open(url)
                            } label: {
                                Image(systemName: "arrow.up.right").frame(width: 16)
                            }
                            .buttonStyle(.borderless)
                            .help("在浏览器中打开")
                            .accessibilityLabel("在浏览器中打开")
                        }
                    }
                    .padding(.vertical, 5)
                    .contextMenu {
                        Button("复制网址") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(visit.address, forType: .string)
                        }
                    }
                }
                .listStyle(.plain)
            }
        } else if model.busy {
            ProgressView("正在导入 Chrome 历史…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text(model.captureError == nil ? "等待首次归档" : "暂时无法显示归档")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var pagination: some View {
        HStack {
            if let page = model.page {
                Text("共 \(page.total.formatted()) 条")
                if page.matching != page.total { Text("· 匹配 \(page.matching.formatted()) 条") }
                Spacer()
                if page.matching > 0 {
                    Text("\((model.offset + 1).formatted())–\(min(model.offset + model.pageSize, page.matching).formatted())")
                        .monospacedDigit()
                }
                Button { model.navigate(by: -1) } label: { Image(systemName: "chevron.left") }
                    .disabled(model.offset == 0)
                    .accessibilityLabel("上一页")
                Button { model.navigate(by: 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(model.offset + model.pageSize >= page.matching)
                    .accessibilityLabel("下一页")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

/// 选择哪些 Chrome 用户参与归档。
private struct ProfileSettings: View {
    @ObservedObject var model: VaultModel
    @Environment(\.dismiss) private var dismiss

    private var current: [ChromeProfile] { model.profiles.filter(\.inChrome) }
    private var removed: [ChromeProfile] { model.profiles.filter { !$0.inChrome } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("归档的用户").font(.title2.bold())
                Text("关闭后不再归档这个用户的新访问记录，已归档的记录会保留，仍可搜索和导出。Chrome 里新添加的用户默认会归档。")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            List {
                if current.isEmpty {
                    Text("没有找到有历史记录的 Chrome 用户。").foregroundStyle(.secondary)
                } else {
                    Section("Chrome 中的用户") {
                        ForEach(current) { profile in
                            Toggle(isOn: Binding(
                                get: { model.isArchiving(profile.id) },
                                set: { model.setArchiving(profile.id, $0) }
                            )) { row(profile) }
                            .toggleStyle(.switch)
                        }
                    }
                }
                if !removed.isEmpty {
                    Section("已不在 Chrome 中") {
                        ForEach(removed) { profile in row(profile) }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            HStack {
                Button("全部开启") { model.setArchiving(current.map(\.id), true) }
                    .disabled(current.allSatisfy { model.isArchiving($0.id) })
                Button("全部关闭") { model.setArchiving(current.map(\.id), false) }
                    .disabled(current.allSatisfy { !model.isArchiving($0.id) })
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 540, height: 500)
    }

    private func row(_ profile: ChromeProfile) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(profile.displayName).fontWeight(.medium)
                    if profile.displayName != profile.id {
                        Text(profile.id).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !profile.email.isEmpty {
                    Text(profile.email).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text("已归档 \(profile.archived.formatted()) 条")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}
