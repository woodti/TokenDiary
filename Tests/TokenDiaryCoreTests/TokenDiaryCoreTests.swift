import Foundation
import Testing
@testable import TokenDiaryCore

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("TokenDiaryTests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private var shanghai: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return calendar
}

private func claudeLine(_ id: String, at time: String = "2026-12-20T02:00:00.000Z", model: String = "claude-opus-5-6", output: Int = 20, cwd: String = "/demo/a") -> String {
    #"{"type":"assistant","timestamp":"\#(time)","requestId":"r-\#(id)","cwd":"\#(cwd)","message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":10,"output_tokens":\#(output),"cache_read_input_tokens":300,"cache_creation_input_tokens":40}}}"# + "\n"
}

private func codexLine(total: Int, input: Int, cached: Int, output: Int, at time: String) -> String {
    #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total)},"last_token_usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"output_tokens":\#(output),"reasoning_output_tokens":3}}}}"# + "\n"
}

private func append(_ text: String, to url: URL) throws {
    let handle = try FileHandle(forWritingTo: url)
    try handle.seekToEnd(); try handle.write(contentsOf: Data(text.utf8)); try handle.close()
}

private let now = LogParser.date("2026-12-20T10:00:00Z")!

@Suite struct ScanTests {
    @Test func claudeRepliesAreCountedOnceAcrossLinesAndFiles() async throws {
        let folder = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let line = claudeLine("m1")
        try (line + line + claudeLine("m2")).write(to: folder.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
        try (line + claudeLine("skip", model: "<synthetic>") + "not json \"usage\"\n").write(to: folder.appendingPathComponent("b.jsonl"), atomically: true, encoding: .utf8)
        let engine = try UsageEngine(storage: nil, roots: [.init(source: .claude, url: folder)], calendar: shanghai)
        #expect(try await engine.scan() == 2)
        let report = try await engine.report(range: .all, now: now)
        #expect(report.total.input == 20 && report.total.output == 40 && report.total.cacheRead == 600 && report.total.cacheWrite == 80 && report.total.messages == 2)
        #expect(report.total.total() == 740)
        #expect(report.total.total(includingCacheReads: false) == 140)
        #expect(try await engine.scan() == 0)
    }

    @Test func appendedAndHalfWrittenLinesArePickedUpLater() async throws {
        let folder = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.jsonl")
        let second = claudeLine("m2"), half = second.index(second.startIndex, offsetBy: 60)
        try (claudeLine("m1") + second[..<half]).write(to: file, atomically: true, encoding: .utf8)
        let engine = try UsageEngine(storage: nil, roots: [.init(source: .claude, url: folder)], calendar: shanghai)
        #expect(try await engine.scan() == 1)
        try append(String(second[half...]), to: file)
        #expect(try await engine.scan() == 1)
        // 文件被重写变短：重新读，但不重复计数
        try claudeLine("m1").write(to: file, atomically: true, encoding: .utf8)
        #expect(try await engine.scan() == 0)
    }

    @Test func codexUsesDeltasAndResumesContextBetweenScans() async throws {
        let folder = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("rollout.jsonl")
        let context = #"{"timestamp":"2026-12-20T01:00:00Z","type":"turn_context","payload":{"model":"gpt-test","cwd":"/demo/b"}}"# + "\n"
        let first = codexLine(total: 120, input: 100, cached: 60, output: 20, at: "2026-12-20T01:00:01Z")
        let repeated = codexLine(total: 120, input: 100, cached: 60, output: 20, at: "2026-12-20T01:00:02Z")
        try (context + first + repeated).write(to: file, atomically: true, encoding: .utf8)
        let engine = try UsageEngine(storage: nil, roots: [.init(source: .codex, url: folder)], calendar: shanghai)
        #expect(try await engine.scan() == 1)
        try append(codexLine(total: 120, input: 100, cached: 60, output: 20, at: "2026-12-20T01:00:03Z")
            + codexLine(total: 200, input: 70, cached: 50, output: 10, at: "2026-12-20T01:00:04Z"), to: file)
        #expect(try await engine.scan() == 1)
        let report = try await engine.report(range: .all, now: now)
        #expect(report.total == TokenCounts(input: 60, output: 30, cacheRead: 110, reasoning: 6, messages: 2, unpriced: 200))
        #expect(report.models.map(\.id) == ["gpt-test"])
        #expect(report.projects.map(\.name) == ["b"])
    }

    @Test func linesLongerThanTheReadChunkSurvive() throws {
        let folder = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.jsonl")
        let text = "x\"usage\"" + String(repeating: "y", count: 500) + "\nskip\n\"usage\"z\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        var lengths: [Int] = []
        let offset = try LineReader.read(file, from: 0, containing: ["\"usage\""], chunk: 7) { lengths.append($0.count) }
        #expect(lengths == [508, 8])
        #expect(offset == UInt64(text.utf8.count))
    }

    @Test func dataSurvivesReopeningAndDeletedLogs() async throws {
        let folder = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let logs = folder.appendingPathComponent("logs"), storage = Storage(directory: folder.appendingPathComponent("data"))
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try claudeLine("m1").write(to: logs.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
        try await UsageEngine(storage: storage, roots: [.init(source: .claude, url: logs)]).scan()
        try FileManager.default.removeItem(at: logs)
        let reopened = try UsageEngine(storage: storage, roots: [.init(source: .claude, url: logs)])
        try await reopened.scan()
        #expect(try await reopened.report(range: .all, now: now).total.messages == 1)
    }
}

@Suite struct ReportTests {
    @Test func daysFollowTheLocalTimeZone() async throws {
        let engine = try UsageEngine(storage: nil, roots: [], calendar: shanghai)
        let events = ["2026-12-19T15:59:59Z", "2026-12-19T16:00:00Z", "2026-12-13T15:59:59Z"].enumerated().map { index, time in
            UsageEvent(key: "\(index)", date: LogParser.date(time)!, source: .claude, model: "m", counts: TokenCounts(output: 1, messages: 1))
        }
        _ = try await engine.insert(events)
        #expect(try await engine.report(range: .today, now: now).total.messages == 1)
        let week = try await engine.report(range: .week, now: now)
        #expect(week.total.messages == 2)
        #expect(week.points.map { shanghai.component(.day, from: $0.date) } == [19, 20])
        #expect(week.projects.first?.name == "未知项目")
        #expect(try await engine.report(range: .today, filter: .init(source: .codex), now: now).isEmpty)
        #expect(try await engine.csv().contains("\"2026-12-20\",\"claude\",\"m\",\"\",\"\",0,1,0,0,0,1,"))
    }

    @Test func projectsCollapseToTheRepository() throws {
        let folder = try temporaryFolder().resolvingSymlinksInPath(); defer { try? FileManager.default.removeItem(at: folder) }
        let repo = folder.appendingPathComponent("repo"), nested = repo.appendingPathComponent("Sources/App"), tree = folder.appendingPathComponent("tree")
        for url in [repo.appendingPathComponent(".git"), nested, tree] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try "gitdir: \(repo.path)/.git/worktrees/tree\n".write(to: tree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        var resolver = ProjectResolver()
        #expect(resolver.project(for: nested.path) == repo.path)
        #expect(resolver.project(for: tree.path) == repo.path)
        #expect(resolver.project(for: repo.path + "/.claude/worktrees/x/Sources") == repo.path)
        #expect(resolver.project(for: "/demo/gone") == "/demo/gone")
    }

    @Test func placeholderReportHasAShortDomain() {
        let domain = Report().domain
        #expect(domain.upperBound.timeIntervalSince(domain.lowerBound) <= 7 * 86_400)
    }

    @Test func numbersAndNamesReadNaturally() {
        #expect(Display.tokens(9_876) == "9,876")
        #expect(Display.tokens(123_456) == "12.3 万")
        #expect(Display.tokens(120_000_000) == "1.20 亿")
        #expect(Display.tokens(99_999_999) == "1.00 亿")
        #expect(Display.model("claude-opus-5-6") == "Opus 5.6")
        #expect(Display.model("claude-haiku-4-5-20251001") == "Haiku 4.5")
        #expect(Display.model("gpt-6.2-sol") == "GPT-6.2 Sol")
    }
}

private func isClose(_ value: Double?, _ expected: Double) -> Bool { value.map { abs($0 - expected) < 1e-9 } ?? false }

@Suite struct PricingTests {
    @Test func officialRatesIncludingCacheTiers() throws {
        let counts = TokenCounts(input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000, cacheWrite: 2_000_000, cacheWriteLong: 1_000_000)
        let opus = try #require(Pricing.cost(model: "claude-opus-5-6", counts: counts))
        #expect(abs(opus - 37.2) < 1e-9)
        #expect(Pricing.cost(model: "claude-haiku-4-5-20251001", counts: TokenCounts(output: 1_000_000)) == 5)
        #expect(Pricing.cost(model: "someone-elses-model", counts: counts) == nil)
    }

    @Test func longPromptsUseTheHigherTier() throws {
        #expect(isClose(Pricing.cost(model: "claude-haiku-5-5", counts: TokenCounts(cacheRead: 100_000)), 0.001))
        #expect(isClose(Pricing.cost(model: "claude-haiku-5-5", counts: TokenCounts(cacheRead: 200_000)), 0.01))
        #expect(isClose(Pricing.cost(model: "gpt-6.2-sol", counts: TokenCounts(input: 300_000, output: 100_000)), 2.7))
    }
}

@Suite struct AccountTests {
    @Test func claudeAccountsComeFromDesktopSessionsOrTheCurrentLogin() async throws {
        let folder = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appendingPathComponent("home"), logs = home.appendingPathComponent("projects")
        let desktop = folder.appendingPathComponent("desktop"), sessions = desktop.appendingPathComponent("acct-desktop/org")
        for url in [logs, sessions] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try #"{"cliSessionId":"s-desktop"}"#.write(to: sessions.appendingPathComponent("local_1.json"), atomically: true, encoding: .utf8)
        try #"{"oauthAccount":{"accountUuid":"acct-cli","emailAddress":"demo@example.com"}}"#.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        func line(_ id: String, session: String, at time: String) -> String {
            claudeLine(id, at: time).replacingOccurrences(of: #""cwd""#, with: #""sessionId":"\#(session)","cwd""#)
        }
        try (line("a", session: "s-desktop", at: "2026-01-01T00:00:00Z") + line("b", session: "s-late", at: "2026-01-01T00:00:00Z")
            + line("c", session: "s-cli", at: "2026-01-01T00:00:00Z") + line("d", session: "s-cli", at: "2999-01-01T00:00:00Z"))
            .write(to: logs.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
        let engine = try UsageEngine(storage: nil, roots: [.init(source: .claude, url: logs, home: home)], claudeSessions: desktop)
        try await engine.scan()
        func byAccount() async throws -> [String: Int] {
            Dictionary(uniqueKeysWithValues: try await engine.report(range: .all, now: now).accounts.map { ($0.id, $0.counts.messages) })
        }
        #expect(try await byAccount() == ["acct-desktop": 1, "acct-cli": 1, "": 2]) // 登录前的终端记录不猜
        try #"{"cliSessionId":"s-late"}"#.write(to: sessions.appendingPathComponent("local_2.json"), atomically: true, encoding: .utf8)
        try await engine.scan()
        #expect(try await byAccount() == ["acct-desktop": 2, "acct-cli": 1, "": 1])
        #expect(try await engine.accounts().first { $0.id == "acct-cli" }?.label == "demo@example.com")
        try await engine.rename(account: "acct-cli", to: "工作")
        try await engine.scan()
        #expect(try await engine.accounts().first { $0.id == "acct-cli" }?.label == "工作")
        #expect(try await engine.report(range: .all, filter: .init(account: "acct-desktop"), now: now).total.messages == 2)
    }

    @Test func streaksAndHabits() async throws {
        let engine = try UsageEngine(storage: nil, roots: [], calendar: shanghai)
        // 12-10 到 12-12 连续三天，12-18、12-19 连续两天；今天（12-20）还没用
        let days = ["10", "11", "12", "18", "19"]
        var events: [UsageEvent] = []
        for day in days {
            let date = try #require(LogParser.date("2026-12-\(day)T15:00:00Z"))
            for index in 0..<5 {
                events.append(UsageEvent(key: "\(day)-\(index)", date: date, source: .codex, model: "m", counts: TokenCounts(output: 1, messages: 1)))
            }
        }
        _ = try await engine.insert(events)
        let activity = try await engine.activity(now: now)
        #expect(activity.currentStreak == 2)
        #expect(activity.longestStreak == 3)
        #expect(activity.days.count == 5)
        let report = try await engine.report(range: .week, now: now)
        #expect(report.previous?.messages == 15)
        #expect(try await engine.report(range: .all, now: now).habit?.title == "夜猫子") // 北京时间 23 点
    }
}

@Suite struct QuotaTests {
    @Test func codexBucketsAndFallback() throws {
        let many = try QuotaParser.codex(Data(#"{"result":{"rateLimits":{"planType":"pro","primary":{"usedPercent":99}},"rateLimitsByLimitId":{"other":{"secondary":{"usedPercent":60,"windowDurationMins":10080}},"codex":{"primary":{"usedPercent":25,"windowDurationMins":300}}}}}"#.utf8))
        #expect(many.windows.map(\.remaining) == [75, 40])
        #expect(many.windows[1].label.contains("7 天"))
        #expect(many.planType == "pro")
        #expect(try QuotaParser.codex(Data(#"{"rateLimits":{"primary":{"usedPercent":0}}}"#.utf8)).windows[0].remaining == 100)
    }

    @Test func unknownIsNeverZeroOrFull() {
        #expect(throws: (any Error).self) { try QuotaParser.codex(Data(#"{"rateLimits":{"primary":{}}}"#.utf8)) }
        #expect(throws: (any Error).self) { try QuotaParser.codex(Data(#"{"rateLimits":{"primary":{"usedPercent":true}}}"#.utf8)) }
        #expect(throws: UsageError("读不到 Codex 额度，请确认已用 ChatGPT 账户登录 Codex")) { try QuotaParser.codex(Data(#"{"error":{"message":"secret"}}"#.utf8)) }
    }

    @Test func expiredAndStaleQuotasAreNotShownAsCurrent() {
        var snapshot = QuotaSnapshot(id: "c", name: "c", observedAt: now, windows: [QuotaWindow(id: "a", label: "a", usedPercent: 80, resetsAt: now.addingTimeInterval(-1))])
        #expect(snapshot.lowestRemaining(at: now) == nil)
        snapshot.windows[0].resetsAt = now.addingTimeInterval(5_000)
        #expect(snapshot.lowestRemaining(at: now) == 20)
        #expect(snapshot.lowestRemaining(at: now.addingTimeInterval(901)) == nil)
    }

    @Test func emptyStatusLineKeepsLastQuota() throws {
        let folder = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let storage = Storage(directory: folder)
        try storage.writeClaude(Data(#"{"session_id":"private","rate_limits":{"five_hour":{"used_percentage":17.5}}}"#.utf8))
        try storage.writeClaude(Data(#"{"model":{"id":"claude"}}"#.utf8))
        #expect(storage.localQuotas().first?.windows.first?.remaining == 82.5)
        #expect(try !String(contentsOf: storage.claudeURL, encoding: .utf8).contains("private"))
    }

    @Test func bridgeKeepsSettingsAndTakesOverFromQuotaBar() throws {
        let folder = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let settings = folder.appendingPathComponent("settings.json")
        let forward = Data("cat | custom".utf8).base64EncodedString()
        func command() throws -> String {
            let root = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as! [String: Any]
            #expect(root["theme"] as? String == "dark")
            return (root["statusLine"] as! [String: Any])["command"] as! String
        }
        try #"{"theme":"dark","statusLine":{"type":"command","command":"cat | custom"}}"#.write(to: settings, atomically: true, encoding: .utf8)
        #expect(ClaudeBridge.status(executable: "/A/QuotaBar", settingsURL: settings) == .notConnected)
        try ClaudeBridge.connect(executable: "/A/QuotaBar", settingsURL: settings)
        #expect(try command() == "'/A/QuotaBar' --claude-statusline --forward '\(forward)'")
        #expect(ClaudeBridge.status(executable: "/B/It's", settingsURL: settings) == .movedAway)
        try ClaudeBridge.connect(executable: "/B/It's", settingsURL: settings)
        #expect(try command() == "'/B/It'\\''s' --claude-statusline --forward '\(forward)'")
        try ClaudeBridge.connect(executable: "/B/It's", settingsURL: settings)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3) // 设置 + 两份备份
    }

    @Test func legacyHistoryImportsOnceWithoutTestData() async throws {
        let folder = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let old = Storage(directory: folder.appendingPathComponent("old")), new = Storage(directory: folder.appendingPathComponent("new"))
        try old.prepare()
        try #"[{"date":"2026-12-19T00:00:00Z","provider":"codex","windowID":"w","label":"7 天","remaining":60,"resetsAt":"2026-12-22T00:00:00Z"},{"date":"2026-12-19T00:00:00Z","provider":"claude","windowID":"w","label":"7 天","remaining":68.5,"resetsAt":"2030-03-17T00:00:00Z"}]"#
            .write(to: old.historyURL, atomically: true, encoding: .utf8)
        let engine = try UsageEngine(storage: new, roots: [])
        try await engine.importLegacy(from: old, to: new)
        try await engine.importLegacy(from: old, to: new)
        #expect(try await engine.quotaHistory(since: .distantPast).map(\.remaining) == [60])
    }

    @Test func codexHandshakeAndTimeout() throws {
        let folder = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let fake = folder.appendingPathComponent("fake-codex")
        func install(_ script: String) throws {
            try script.write(to: fake, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        }
        try install("""
        #!/bin/sh
        read first; printf '%s\\n' '{"id":1,"result":{}}'
        read second; read third
        printf '%s\\n' '{"method":"notification"}' '{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":42}}}}'
        """)
        #expect(try CodexClient.fetch(path: fake.path, timeout: 5).windows[0].remaining == 58)
        try install("#!/bin/sh\nread first\nread second\n")
        #expect(throws: (any Error).self) { try CodexClient.fetch(path: fake.path, timeout: 0.3) }
        try install("#!/bin/sh\nexit 1\n") // 立刻退出也不能让应用被 SIGPIPE 杀掉
        #expect(throws: (any Error).self) { try CodexClient.fetch(path: fake.path, timeout: 2) }
    }
}
