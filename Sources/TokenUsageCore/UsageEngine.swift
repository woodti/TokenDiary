import Foundation

/// 唯一的数据入口：增量扫描日志、保存、统计。
public actor UsageEngine {
    public struct LogRoot: Sendable {
        public var source: UsageSource
        public var url: URL
        /// 这批日志所属的配置目录，用来读取当前登录的是哪个账号。
        public var home: URL?
        var isCowork: Bool { url.lastPathComponent == "local-agent-mode-sessions" }
        public init(source: UsageSource, url: URL, home: URL? = nil) { self.source = source; self.url = url; self.home = home }
    }

    private let database: Database
    private let roots: [LogRoot]
    private let calendar: Calendar
    private var projects = ProjectResolver()
    private var claudeAccounts: ClaudeAccounts

    /// `storage` 为 nil 时只在内存里保存，用于演示和测试。
    public init(storage: Storage?, roots: [LogRoot], calendar: Calendar = .current, claudeSessions: URL? = nil) throws {
        try storage?.prepare()
        database = try Database(url: storage?.databaseURL)
        self.roots = roots
        self.calendar = calendar
        claudeAccounts = ClaudeAccounts(sessionsFolder: claudeSessions ?? ClaudeAccounts.defaultSessionsFolder)
        try Self.reprice(database)
    }

    private static func reprice(_ database: Database) throws {
        guard try database.meta("pricing") != String(Pricing.version) else { return }
        let rows = try database.query("SELECT key, model, input, output, cache_read, cache_write, cache_write_long FROM events") {
            ($0.text(0), $0.text(1), TokenCounts(input: $0.int(2), output: $0.int(3), cacheRead: $0.int(4), cacheWrite: $0.int(5), cacheWriteLong: $0.int(6)))
        }
        try database.transaction {
            for (key, model, counts) in rows {
                try database.execute("UPDATE events SET cost = ? WHERE key = ?", [Pricing.cost(model: model, counts: counts), key])
            }
            try database.setMeta("pricing", String(Pricing.version))
        }
    }

    public static func defaultRoots() -> [LogRoot] {
        let environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        func folder(_ key: String, _ fallback: String) -> URL {
            environment[key].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(fallback)
        }
        // 多账号常见的做法是另建 ~/.claude-work 这样的配置目录，一起找出来。
        func siblings(_ prefix: String, containing child: String) -> [URL] {
            ((try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []).filter {
                $0.lastPathComponent.hasPrefix(prefix + "-") && FileManager.default.fileExists(atPath: $0.appendingPathComponent(child).path)
            }
        }
        func unique(_ urls: [URL]) -> [URL] {
            var seen = Set<String>()
            return urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
        }
        let claude = unique([folder("CLAUDE_CONFIG_DIR", ".claude"), home.appendingPathComponent(".claude")] + siblings(".claude", containing: "projects"))
        let codex = unique([folder("CODEX_HOME", ".codex"), home.appendingPathComponent(".codex")] + siblings(".codex", containing: "sessions"))
        let cowork = ["Claude", "Claude-3p"].map { home.appendingPathComponent("Library/Application Support/\($0)/local-agent-mode-sessions") }
        let data = environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".local/share")
        return claude.map { LogRoot(source: .claude, url: $0.appendingPathComponent("projects"), home: $0) }
            + codex.flatMap { home in ["sessions", "archived_sessions"].map { LogRoot(source: .codex, url: home.appendingPathComponent($0), home: home) } }
            + cowork.map { LogRoot(source: .claude, url: $0) }
            + antigravityHomes().map { LogRoot(source: .antigravity, url: $0.appendingPathComponent("conversations")) }
            + [LogRoot(source: .opencode, url: data.appendingPathComponent("opencode"))]
    }

    /// 桌面应用、agy 和 IDE 各有一个目录：~/.gemini/antigravity、antigravity-cli、antigravity-ide。
    static func antigravityHomes() -> [URL] {
        let gemini = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini")
        return ["antigravity", "antigravity-cli", "antigravity-ide"].map { gemini.appendingPathComponent($0) }
    }

    /// 返回新增的回复数。读不了的单个文件会跳过，下次再试。
    @discardableResult
    public func scan() throws -> Int {
        var known: [String: (size: Int, mtime: Double, offset: Int, state: String)] = [:]
        for row in try database.query("SELECT path, size, mtime, offset, state FROM files", map: {
            ($0.text(0), ($0.int(1), $0.double(2), $0.int(3), $0.text(4)))
        }) { known[row.0] = row.1 }

        var added = 0
        claudeAccounts.reload()
        for root in roots {
            let login = try root.source == .claude ? currentLogin(root) : nil
            for (url, size, mtime) in Self.logs(in: root) {
                let previous = known[url.path]
                if let previous, previous.size == size, previous.mtime == mtime { continue }
                // 文件变短说明被重写过，从头读；重复的回复靠主键去掉。
                if root.source == .antigravity || root.source == .opencode {
                    guard let result = try? StoreReader.read(url, source: root.source, from: previous?.offset ?? 0) else { continue }
                    try database.transaction {
                        added += try insert(result.events, login: nil)
                        try save(file: url, size, mtime, result.offset, "")
                    }
                    continue
                }
                let resume = previous.flatMap { $0.offset <= size ? $0 : nil }
                var state = resume.flatMap { try? JSONDecoder().decode(ParserState.self, from: Data($0.state.utf8)) } ?? ParserState()
                var events: [UsageEvent] = []
                guard let offset = try? LineReader.read(url, from: UInt64(resume?.offset ?? 0), containing: LogParser.needles(for: root.source), body: { line in
                    if var event = LogParser.parse(line, source: root.source, state: &state) {
                        // Cowork 的工作目录是每次任务的临时沙盒，不是项目。
                        if root.isCowork { event.directory = "Cowork" }
                        events.append(event)
                    }
                }) else { continue }
                let saved = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
                try database.transaction {
                    added += try insert(events, login: login)
                    try save(file: url, size, mtime, Int(offset), saved)
                }
            }
        }
        // 会话文件可能比第一条回复晚写入，补上当时没对上的。
        for session in try database.query("SELECT DISTINCT session FROM events WHERE account = '' AND source = 'claude'", map: { $0.text(0) }) {
            guard let account = claudeAccounts.bySession[session] else { continue }
            try remember(account, source: .claude)
            try database.execute("UPDATE events SET account = ? WHERE session = ? AND account = ''", [account, session])
        }
        return added
    }

    private func save(file: URL, _ size: Int, _ mtime: Double, _ offset: Int, _ state: String) throws {
        try database.execute("INSERT OR REPLACE INTO files (path, size, mtime, offset, state) VALUES (?, ?, ?, ?, ?)", [file.path, size, mtime, offset, state])
    }

    private typealias Login = (id: String, since: Date)

    private func currentLogin(_ root: LogRoot) throws -> Login? {
        guard let home = root.home, let login = ClaudeAccounts.login(home: home) else { return nil }
        try remember(login.id, source: .claude, label: login.label)
        let key = "login:" + home.path
        let saved = try database.meta(key)?.split(separator: "|").map(String.init) ?? []
        if saved.count == 2, saved[0] == login.id, let since = Double(saved[1]) { return (login.id, Date(timeIntervalSince1970: since)) }
        let now = Date()
        try database.setMeta(key, "\(login.id)|\(now.timeIntervalSince1970)")
        return (login.id, now)
    }

    private func remember(_ account: String, source: UsageSource, label: String = "") throws {
        try database.execute("""
            INSERT INTO accounts (id, source, label) VALUES (?, ?, ?)
            ON CONFLICT (id) DO UPDATE SET label = excluded.label WHERE excluded.label != '' AND excluded.label != label
            """, [account, source.rawValue, label])
    }

    func insert(_ events: [UsageEvent]) throws -> Int { try insert(events, login: nil) }

    private func insert(_ events: [UsageEvent], login: Login?) throws -> Int {
        var added = 0
        var seen = Set<String>()
        for event in events {
            let c = event.counts
            var account = event.account
            if account.isEmpty, event.source == .claude {
                account = claudeAccounts.bySession[event.session] ?? login.flatMap { event.date >= $0.since ? $0.id : nil } ?? ""
            }
            if !account.isEmpty, seen.insert(account).inserted {
                // 这些工具的记录里没有账号，整个来源算一个。
                try remember(account, source: event.source, label: account == event.source.rawValue ? event.source.name : "")
            }
            added += try database.execute("""
                INSERT INTO events (key, ts, source, model, project, session, account,
                    input, output, cache_read, cache_write, cache_write_long, reasoning, cost)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (key) DO UPDATE SET input = excluded.input, output = excluded.output, cache_read = excluded.cache_read,
                    cache_write = excluded.cache_write, reasoning = excluded.reasoning, cost = excluded.cost
                WHERE source IN ('antigravity', 'opencode')
                    AND excluded.input + excluded.output + excluded.cache_read + excluded.cache_write > input + output + cache_read + cache_write
                """, [event.key, Int(event.date.timeIntervalSince1970), event.source.rawValue, event.model, projects.project(for: event.directory),
                      event.session, account, c.input, c.output, c.cacheRead, c.cacheWrite, c.cacheWriteLong, c.reasoning,
                      Pricing.cost(model: event.model, counts: c)])
        }
        return added
    }

    // MARK: 账号

    public func accounts() throws -> [Account] {
        try database.query("SELECT id, source, label, alias FROM accounts ORDER BY source, id") {
            let id = $0.text(0), label = $0.text(2), alias = $0.text(3)
            let source = UsageSource(rawValue: $0.text(1)) ?? .claude
            return Account(id: id, source: source, label: !alias.isEmpty ? alias : !label.isEmpty ? label : "\(source.name) \(id.prefix(4))")
        }
    }

    /// 传空字符串恢复原名。
    public func rename(account id: String, to alias: String) throws {
        try database.execute("UPDATE accounts SET alias = ? WHERE id = ?", [alias.trimmingCharacters(in: .whitespacesAndNewlines), id])
    }

    private static func logs(in root: LogRoot) -> [(URL, Int, Double)] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        func entry(_ url: URL) -> (URL, Int, Double)? {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate?.timeIntervalSince1970 ?? 0)
        }
        if root.source == .antigravity || root.source == .opencode {
            let files = (try? FileManager.default.contentsOfDirectory(at: root.url, includingPropertiesForKeys: nil)) ?? []
            return files.filter { $0.pathExtension == "db" && (root.source == .antigravity || $0.lastPathComponent.hasPrefix("opencode")) }.compactMap { url in
                // 新内容先写进 -wal，只看主文件会漏掉更新。
                guard let main = entry(url) else { return nil }
                let wal = entry(URL(fileURLWithPath: url.path + "-wal"))
                return (url, main.1 + (wal?.1 ?? 0), max(main.2, wal?.2 ?? 0))
            }
        }
        guard let files = FileManager.default.enumerator(at: root.url, includingPropertiesForKeys: Array(keys)) else { return [] }
        return files.compactMap { item in
            guard let url = item as? URL else { return nil }
            if root.isCowork {
                // 任务目录里可能有用户的大文件夹，只找会话记录。
                if ["node_modules", ".git"].contains(url.lastPathComponent) || (files.level > 8 && !url.path.contains("/.claude/")) { files.skipDescendants() }
                guard url.path.contains("/.claude/projects/") else { return nil }
            }
            return url.pathExtension == "jsonl" ? entry(url) : nil
        }
    }

    public func report(range: ReportRange, filter: UsageFilter = UsageFilter(), now: Date = Date()) throws -> Report {
        try database.report(range: range, filter: filter, now: now, calendar: calendar)
    }

    public func activity(filter: UsageFilter = UsageFilter(), now: Date = Date()) throws -> Activity {
        try database.activity(filter: filter, now: now, calendar: calendar)
    }

    /// 历史总用量从高到低，用来给模型固定颜色。
    public func modelRanking() throws -> [String] {
        try database.query("SELECT model FROM events GROUP BY model ORDER BY SUM(input + output + cache_read + cache_write) DESC, model") { $0.text(0) }
    }

    public func csv() throws -> String { try database.csv(calendar: calendar) }

    // MARK: 额度历史

    /// 数值没变时最多 15 分钟记一次。
    public func record(_ snapshot: QuotaSnapshot, now: Date = Date()) throws {
        guard !snapshot.stale(at: now) else { return }
        for window in snapshot.windows where !window.expired(at: now) {
            let last = try database.query("SELECT ts, remaining FROM quota_samples WHERE provider = ? AND window = ? ORDER BY ts DESC LIMIT 1",
                                          [snapshot.id, window.id]) { ($0.int(0), $0.double(1)) }.first
            let ts = Int(snapshot.observedAt.timeIntervalSince1970)
            if let last, last.0 >= ts || (last.1 == window.remaining && ts - last.0 < 900) { continue }
            try save(provider: snapshot.id, window: window.id, label: window.label, ts: ts, remaining: window.remaining, resetsAt: window.resetsAt)
        }
    }

    public func quotaHistory(since: Date) throws -> [QuotaSample] {
        try database.query("SELECT provider, window, label, ts, remaining FROM quota_samples WHERE ts >= ? ORDER BY ts", [Int(since.timeIntervalSince1970)]) {
            QuotaSample(provider: $0.text(0), window: $0.text(1), label: $0.text(2), date: Date(timeIntervalSince1970: Double($0.int(3))), remaining: $0.double(4))
        }
    }

    private func save(provider: String, window: String, label: String, ts: Int, remaining: Double, resetsAt: Date?) throws {
        try database.execute("INSERT OR IGNORE INTO quota_samples (provider, window, ts, label, remaining, resets_at) VALUES (?, ?, ?, ?, ?, ?)",
                             [provider, window, ts, label, remaining, resetsAt.map { Int($0.timeIntervalSince1970) }])
    }

    /// 首次启动时读入 QuotaBar 的额度历史和自定义来源。原文件不动。
    public func importLegacy(from legacy: Storage, to storage: Storage) throws {
        guard try database.meta("legacyImported") == nil else { return }
        struct Sample: Decodable { var date: Date, provider: String, windowID: String, label: String, remaining: Double, resetsAt: Date? }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let samples = (try? decoder.decode([Sample].self, from: Data(contentsOf: legacy.historyURL))) ?? []
        try database.transaction {
            for s in samples {
                // 重置时间远在一个多月之后的是测试数据，真实窗口最长约一个月。
                if let reset = s.resetsAt, reset.timeIntervalSince(s.date) > 40 * 86_400 { continue }
                try save(provider: s.provider, window: s.windowID, label: s.label, ts: Int(s.date.timeIntervalSince1970), remaining: s.remaining, resetsAt: s.resetsAt)
            }
            try database.setMeta("legacyImported", "1")
        }
        for file in (try? FileManager.default.contentsOfDirectory(at: legacy.providersURL, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "json" {
            try? FileManager.default.copyItem(at: file, to: storage.providersURL.appendingPathComponent(file.lastPathComponent))
        }
    }

    // MARK: 演示

    /// 完全虚构的数据，用于截图和预览。
    public static func demo(now: Date = Date(), calendar: Calendar = .current) async throws -> UsageEngine {
        let engine = try UsageEngine(storage: nil, roots: [], calendar: calendar)
        var seed: UInt64 = 42
        func random(_ range: ClosedRange<Int>) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + Int((seed >> 33) % UInt64(range.count))
        }
        let folders = ["/demo/weather-app", "/demo/recipe-box", "/demo/blog", "/demo/pixel-game", "/demo/notes-sync"]
        let today = calendar.startOfDay(for: now)
        var events: [UsageEvent] = []
        for day in 0..<200 {
            guard let start = calendar.date(byAdding: .day, value: -day, to: today) else { continue }
            if day > 23, random(0...9) < 2 { continue }
            let busy = (calendar.isDateInWeekend(start) ? 6 : 18) * max(35, 100 - day / 3) / 100
            for index in 0..<(busy + random(0...16)) {
                let date = start.addingTimeInterval(Double(random(9 * 3600...24 * 3600 - 1)))
                guard date <= now else { continue }
                let pick = random(0...19)
                let source: UsageSource = pick < 6 ? .codex : pick < 10 ? .antigravity : pick < 11 ? .opencode : .claude
                let codex = source != .claude
                let model = source == .antigravity ? "gemini-4-neon" : source == .opencode ? "deepseek-v4.1-flash" : codex ? ["gpt-6.2-sol", "gpt-5.3-codex"][random(0...3) / 3] : ["claude-opus-5-6", "claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-5-5"][random(0...3)]
                let work = random(0...9) < 4
                let written = codex ? 0 : random(4_000...60_000)
                events.append(UsageEvent(
                    key: "demo:\(day):\(index)", date: date, source: source, model: model, directory: folders[min(random(0...4), random(0...4))],
                    session: "demo-\(day)-\(index / 6)", account: source == .codex ? "demo-codex" : codex ? source.rawValue : work ? "demo-work" : "demo-home",
                    counts: TokenCounts(input: random(800...9_000), output: random(2_000...26_000), cacheRead: random(120_000...900_000), cacheWrite: written,
                                        cacheWriteLong: written, reasoning: codex ? random(200...1_500) : 0, messages: 1)))
            }
        }
        try await engine.load(events)
        for (id, name) in [("demo-home", "个人"), ("demo-work", "工作"), ("demo-codex", "Codex 个人")] { try await engine.rename(account: id, to: name) }
        for step in 0..<84 {
            let date = now.addingTimeInterval(Double(step - 83) * 7_200)
            for (provider, floor) in [("claude", 58.0), ("codex", 71.0)] {
                let phase = Double((step + (provider == "codex" ? 30 : 0)) % 60) / 60
                try await engine.record(QuotaSnapshot(id: provider, name: provider, observedAt: date, windows: [
                    QuotaWindow(id: "7d", label: "7 天", usedPercent: (phase * (100 - floor) * 1.4).rounded()),
                ]), now: date)
            }
        }
        return engine
    }

    private func load(_ events: [UsageEvent]) throws { try database.transaction { _ = try insert(events) } }
}
