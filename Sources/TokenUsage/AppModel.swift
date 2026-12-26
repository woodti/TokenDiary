import AppKit
import Observation
import ServiceManagement
import SwiftUI
import TokenUsageCore
import UniformTypeIdentifiers

enum MenuBarStyle: String, CaseIterable, Identifiable {
    case tokens, quota, icon
    var id: String { rawValue }
    var name: String {
        switch self {
        case .tokens: "今日用量"
        case .quota: "最低剩余额度"
        case .icon: "只显示图标"
        }
    }
}

enum Page: String, CaseIterable, Identifiable {
    case overview, models, projects, accounts, quota
    var id: String { rawValue }
    var name: String {
        switch self {
        case .overview: "概览"
        case .models: "模型"
        case .projects: "项目"
        case .accounts: "账号"
        case .quota: "额度"
        }
    }
    var symbol: String {
        switch self {
        case .overview: "chart.bar.xaxis"
        case .models: "cpu"
        case .projects: "folder"
        case .accounts: "person.crop.circle"
        case .quota: "gauge.with.needle"
        }
    }
}

@MainActor @Observable
final class AppModel {
    static let shared = AppModel(demo: CommandLine.arguments.contains("--demo"))
    static let website = URL(string: "https://github.com/woodti/TokenUsage")!

    let isDemo: Bool
    private(set) var report: Report?
    private(set) var today = Report()
    private(set) var week = Report()
    private(set) var activity = Activity()
    private(set) var accounts: [Account] = []
    private(set) var modelRanking: [String] = []
    private(set) var quotas: [QuotaSnapshot] = []
    private(set) var quotaHistory: [QuotaSample] = []
    private(set) var codexError: String?
    private(set) var antigravityError: String?
    private(set) var isRefreshing = false
    private(set) var bridge = ClaudeBridge.Status.notConnected
    private(set) var now = Date()
    var alert: String?
    var page: Page? = .overview
    var isSharing = false
    var filter = UsageFilter() { didSet { if filter != oldValue { reload() } } }
    var range = ReportRange(rawValue: UserDefaults.standard.string(forKey: "range") ?? "") ?? .week {
        didSet { if range != oldValue { UserDefaults.standard.set(range.rawValue, forKey: "range"); reload() } }
    }
    var countsCacheReads = UserDefaults.standard.object(forKey: "countsCacheReads") as? Bool ?? true {
        didSet { UserDefaults.standard.set(countsCacheReads, forKey: "countsCacheReads") }
    }
    var menuBarStyle = MenuBarStyle(rawValue: UserDefaults.standard.string(forKey: "menuBarStyle") ?? "") ?? .tokens {
        didSet { UserDefaults.standard.set(menuBarStyle.rawValue, forKey: "menuBarStyle") }
    }
    var codexPath = UserDefaults.standard.string(forKey: "codexPath") ?? "" {
        didSet { UserDefaults.standard.set(codexPath, forKey: "codexPath"); Task { await refresh(quota: true) } }
    }

    private var engine: UsageEngine?
    private var lastQuotaCheck = Date.distantPast
    private var started = false

    private init(demo: Bool) { isDemo = demo }

    // MARK: 刷新

    func start() {
        guard !started else { return }
        started = true
        Task {
            do {
                if isDemo {
                    engine = try await UsageEngine.demo()
                    quotas = Self.demoQuotas()
                } else {
                    let engine = try UsageEngine(storage: .standard, roots: UsageEngine.defaultRoots())
                    try await engine.importLegacy(from: .legacy, to: .standard)
                    self.engine = engine
                }
            } catch { alert = error.localizedDescription }
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// 日志每分钟增量扫一次；额度每 5 分钟问一次 Codex 和 Antigravity。
    func refresh(quota force: Bool = false) async {
        guard let engine, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do { try await engine.scan() } catch { alert = error.localizedDescription }
        await update()
        guard !isDemo else { quotas = Self.demoQuotas(); return }
        bridge = Bundle.main.executablePath.map { ClaudeBridge.status(executable: $0) } ?? .notConnected
        let asked = ["codex", "antigravity"]
        quotas = quotas.filter { asked.contains($0.id) } + Storage.standard.localQuotas()
        if force || Date().timeIntervalSince(lastQuotaCheck) >= 300 {
            lastQuotaCheck = Date()
            let path = codexPath
            switch await Task.detached(operation: { Result { try CodexClient.fetch(path: path) } }).value {
            case .success(let snapshot): replace(snapshot); codexError = nil
            case .failure(let error): codexError = error.localizedDescription
            }
            do {
                if let snapshot = try await AntigravityClient.fetch() { replace(snapshot) }
                antigravityError = nil
            } catch { antigravityError = error.localizedDescription }
        }
        for snapshot in quotas { try? await engine.record(snapshot) }
        await update()
    }

    private func replace(_ snapshot: QuotaSnapshot) {
        let order = ["claude", "codex", "antigravity"]
        quotas = (quotas.filter { $0.id != snapshot.id } + [snapshot]).sorted {
            (order.firstIndex(of: $0.id) ?? order.count, $0.name) < (order.firstIndex(of: $1.id) ?? order.count, $1.name)
        }
    }

    var usesAntigravity: Bool { accounts.contains { $0.source == .antigravity } }

    private func reload() { Task { await update() } }

    private func update() async {
        guard let engine else { return }
        now = Date()
        let (range, filter) = (range, filter)
        do {
            let report = try await engine.report(range: range, filter: filter)
            let activity = try await engine.activity(filter: filter)
            accounts = try await engine.accounts()
            modelRanking = try await engine.modelRanking()
            today = try await engine.report(range: .today)
            week = try await engine.report(range: .week)
            quotaHistory = try await engine.quotaHistory(since: now.addingTimeInterval(-7 * 86_400))
            // 等待期间换了筛选，丢掉旧结果
            if range == self.range, filter == self.filter { self.report = report; self.activity = activity }
        } catch { alert = error.localizedDescription }
    }

    // MARK: 显示

    func total(_ counts: TokenCounts) -> Int { counts.total(includingCacheReads: countsCacheReads) }

    func accountName(_ id: String) -> String {
        id.isEmpty ? "未知账号" : accounts.first { $0.id == id }?.label ?? id
    }

    /// 颜色跟着模型走，筛选后也不变；排在第四名以后的归到“其他”。
    static let modelColors: [Color] = [.blue, .orange, .indigo, .green]
    func modelGroup(_ model: String) -> (name: String, color: Color, order: Int) {
        guard let index = modelRanking.firstIndex(of: model), index < Self.modelColors.count else { return ("其他", .gray, Self.modelColors.count) }
        return (Display.model(model), Self.modelColors[index], index)
    }

    func accountGroup(_ id: String) -> (name: String, color: Color, order: Int) {
        guard let index = accounts.firstIndex(where: { $0.id == id }), index < Self.modelColors.count else { return (id.isEmpty ? "未知账号" : "其他", .gray, Self.modelColors.count) }
        return (accounts[index].label, Self.modelColors[index], index)
    }

    func rename(account: String, to name: String) {
        Task {
            do { try await engine?.rename(account: account, to: name); await update() }
            catch { alert = error.localizedDescription }
        }
    }

    var menuBarText: String? {
        switch menuBarStyle {
        case .tokens: Display.tokens(total(today.total))
        case .quota: quotas.compactMap { $0.lowestRemaining(at: now) }.min().map { "\(Int($0))%" } ?? "—"
        case .icon: nil
        }
    }

    // MARK: 操作

    func connectClaude() {
        guard let executable = Bundle.main.executablePath else { return }
        do {
            try ClaudeBridge.connect(executable: executable)
            bridge = .connected
            alert = "已接入，原来的设置有备份。在终端里用一次 Claude Code，额度就会出现。"
        } catch { alert = error.localizedDescription }
    }

    func chooseCodex() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.message = "选择 codex 可执行文件"
        if panel.runModal() == .OK, let url = panel.url { codexPath = url.path }
    }

    func exportCSV() {
        guard let engine else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Token 用量.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do { try await engine.csv().write(to: url, atomically: true, encoding: .utf8) }
            catch { alert = "导出失败：\(error.localizedDescription)" }
        }
    }

    var opensAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                if SMAppService.mainApp.status == .requiresApproval { alert = "请在系统设置 → 通用 → 登录项里允许 Token 用量。" }
            } catch { alert = "登录项设置失败：\(error.localizedDescription)" }
        }
    }

    private static func demoQuotas() -> [QuotaSnapshot] {
        let now = Date()
        return [
            QuotaSnapshot(id: "codex", name: "Codex", windows: [
                QuotaWindow(id: "5h", label: "5 小时", usedPercent: 28, resetsAt: now.addingTimeInterval(7_920)),
                QuotaWindow(id: "7d", label: "7 天", usedPercent: 21, resetsAt: now.addingTimeInterval(280_000)),
            ], planType: "plus"),
            QuotaSnapshot(id: "claude", name: "Claude Code", windows: [
                QuotaWindow(id: "5h", label: "5 小时", usedPercent: 84, resetsAt: now.addingTimeInterval(4_500)),
                QuotaWindow(id: "7d", label: "7 天", usedPercent: 22, resetsAt: now.addingTimeInterval(410_000)),
            ]),
            QuotaSnapshot(id: "antigravity", name: "Antigravity", windows: [
                QuotaWindow(id: "5h", label: "Gemini · 5 小时", usedPercent: 35, resetsAt: now.addingTimeInterval(9_000)),
                QuotaWindow(id: "7d", label: "Gemini · 7 天", usedPercent: 12, resetsAt: now.addingTimeInterval(330_000)),
            ]),
        ]
    }
}

extension UsageSource {
    var color: Color {
        switch self {
        case .claude: .orange
        case .codex: .blue
        case .antigravity: .green
        case .opencode: .indigo
        }
    }
    var symbol: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "terminal"
        case .antigravity: "arrow.up.forward.circle"
        case .opencode: "chevron.left.forwardslash.chevron.right"
        }
    }
}
