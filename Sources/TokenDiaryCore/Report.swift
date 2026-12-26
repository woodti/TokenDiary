import Foundation

public enum ReportRange: String, CaseIterable, Sendable, Identifiable {
    case today, week, month, all
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .today: "今天"
        case .week: "近 7 天"
        case .month: "近 30 天"
        case .all: "全部"
        }
    }
    var days: Int? {
        switch self {
        case .today: 1
        case .week: 7
        case .month: 30
        case .all: nil
        }
    }
}

public struct UsageFilter: Equatable, Sendable {
    public var source: UsageSource?
    public var account: String?
    public var model: String?
    public var project: String?
    public init(source: UsageSource? = nil, account: String? = nil, model: String? = nil, project: String? = nil) {
        self.source = source; self.account = account; self.model = model; self.project = project
    }
    public var isActive: Bool { self != UsageFilter() }

    fileprivate func clause(from start: Date?, to end: Date? = nil) -> (sql: String, values: [Any?]) {
        var sql = ["ts >= ?"], values: [Any?] = [start.map { Int($0.timeIntervalSince1970) } ?? 0]
        if let end { sql.append("ts < ?"); values.append(Int(end.timeIntervalSince1970)) }
        for (column, value) in [("source", source?.rawValue), ("account", account), ("model", model), ("project", project)] {
            if let value { sql.append("\(column) = ?"); values.append(value) }
        }
        return (sql.joined(separator: " AND "), values)
    }
}

public struct Report: Sendable, Equatable {
    public struct Point: Sendable, Equatable {
        public var date: Date
        public var source: UsageSource
        public var model: String
        public var account: String
        public var counts: TokenCounts
    }
    public struct Item: Sendable, Equatable, Identifiable {
        /// 模型原名、项目路径或账号 ID。
        public var id: String
        public var name: String
        public var source: UsageSource?
        public var counts: TokenCounts
        public var sessions: Int
    }
    public var range = ReportRange.today
    public var unit: Calendar.Component = .day
    /// 横轴范围：从区间起点到当前时段结束，没用的日子也留出位置。
    /// 数据没读完前也必须是个短区间：图表按天画刻度，范围太大会卡死。
    public var domain: ClosedRange<Date> = Date(timeIntervalSinceNow: -86_400) ... Date()
    public var total = TokenCounts()
    public var sessions = 0
    /// 上一个同样长、同样进度的时段；选“全部”时没有。
    public var previous: TokenCounts?
    public var bySource: [UsageSource: TokenCounts] = [:]
    public var points: [Point] = []
    public var models: [Item] = []
    public var projects: [Item] = []
    public var accounts: [Item] = []
    /// 0–23 点各有多少次回复。
    public var hours = [Int](repeating: 0, count: 24)
    public var weekendMessages = 0
    public init() {}
    public var isEmpty: Bool { total.messages == 0 }

    /// 从使用时段看出的习惯，给分享卡片用。
    public var habit: (title: String, detail: String)? {
        guard total.messages >= 20 else { return nil }
        let all = Double(total.messages)
        func replies(_ range: Range<Int>) -> Double { Double(hours[range].reduce(0, +)) }
        let night = (replies(22..<24) + replies(0..<5)) / all
        let morning = replies(5..<10) / all
        let weekend = Double(weekendMessages) / all
        func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }
        if night >= 0.35 { return ("夜猫子", "\(percent(night)) 的对话在晚上 10 点以后") }
        if morning >= 0.35 { return ("早起的人", "\(percent(morning)) 的对话在上午 10 点以前") }
        if weekend >= 0.4 { return ("周末型选手", "\(percent(weekend)) 的对话在周末") }
        let peak = hours.indices.max { hours[$0] < hours[$1] } ?? 0
        return ("稳定输出型", "最常在 \(peak) 点开工")
    }
}

/// 近一年的每日用量，和筛选有关，和时间范围无关。
public struct Activity: Sendable, Equatable {
    public var days: [Date: TokenCounts] = [:]
    public var currentStreak = 0
    public var longestStreak = 0
    public func peak(in range: ClosedRange<Date>? = nil, by value: (TokenCounts) -> Int) -> (date: Date, value: Int)? {
        days.filter { range?.contains($0.key) ?? true }.map { (date: $0.key, value: value($0.value)) }.max { $0.value < $1.value }
    }
    public init() {}
}

extension Database {
    private static let sums = """
        SUM(input), SUM(output), SUM(cache_read), SUM(cache_write), SUM(cache_write_long), SUM(reasoning), COUNT(*),
        TOTAL(cost), SUM(CASE WHEN cost IS NULL THEN input + output + cache_read + cache_write ELSE 0 END)
        """

    private static func counts(_ row: Row, from c: Int32) -> TokenCounts {
        TokenCounts(input: row.int(c), output: row.int(c + 1), cacheRead: row.int(c + 2), cacheWrite: row.int(c + 3), cacheWriteLong: row.int(c + 4),
                    reasoning: row.int(c + 5), messages: row.int(c + 6), cost: row.double(c + 7), unpriced: row.int(c + 8))
    }

    func report(range: ReportRange, filter: UsageFilter, now: Date, calendar: Calendar) throws -> Report {
        var report = Report()
        report.range = range
        let today = calendar.startOfDay(for: now)
        let start = range.days.flatMap { calendar.date(byAdding: .day, value: 1 - $0, to: today) }
        let (clause, values) = filter.clause(from: start)

        // 各地时区都对齐到 15 分钟，先在 SQL 里压到这个粒度，再按本地日历归到小时、天或月。
        let slots = try query("SELECT ts / 900 * 900, source, model, account, \(Self.sums) FROM events WHERE \(clause) GROUP BY 1, 2, 3, 4 ORDER BY 1", values) {
            (Date(timeIntervalSince1970: Double($0.int(0))), $0.text(1), $0.text(2), $0.text(3), Self.counts($0, from: 4))
        }
        let first = start ?? slots.first?.0 ?? today
        report.unit = range == .today ? .hour : now.timeIntervalSince(first) > 100 * 86_400 ? .month : .day
        let lower = calendar.dateInterval(of: report.unit, for: first)?.start ?? first
        let upper = range == .today ? calendar.date(byAdding: .day, value: 1, to: today) ?? now : calendar.dateInterval(of: report.unit, for: now)?.end ?? now
        report.domain = lower ... max(lower, upper)

        struct Key: Hashable { var date: Date, source: UsageSource, model: String, account: String }
        var buckets: [Key: TokenCounts] = [:]
        for (date, name, model, account, counts) in slots {
            guard let source = UsageSource(rawValue: name) else { continue }
            let bucket = calendar.dateInterval(of: report.unit, for: date)?.start ?? date
            buckets[Key(date: bucket, source: source, model: model, account: account), default: TokenCounts()] += counts
            report.bySource[source, default: TokenCounts()] += counts
            report.total += counts
            report.hours[calendar.component(.hour, from: date)] += counts.messages
            if calendar.isDateInWeekend(date) { report.weekendMessages += counts.messages }
        }
        report.points = buckets.map { Report.Point(date: $0.key.date, source: $0.key.source, model: $0.key.model, account: $0.key.account, counts: $0.value) }
            .sorted { ($0.date, $0.source.rawValue, $0.model, $0.account) < ($1.date, $1.source.rawValue, $1.model, $1.account) }
        report.sessions = try query("SELECT COUNT(DISTINCT session) FROM events WHERE \(clause)", values) { $0.int(0) }.first ?? 0

        if let days = range.days, let start, let before = calendar.date(byAdding: .day, value: -days, to: start),
           let until = calendar.date(byAdding: .day, value: -days, to: now) {
            let (clause, values) = filter.clause(from: before, to: until)
            report.previous = try query("SELECT \(Self.sums) FROM events WHERE \(clause)", values) { Self.counts($0, from: 0) }.first
        }

        func items(_ column: String, name: (String) -> String) throws -> [Report.Item] {
            try query("SELECT \(column), MIN(source), MAX(source), COUNT(DISTINCT session), \(Self.sums) FROM events WHERE \(clause) GROUP BY 1", values) {
                Report.Item(id: $0.text(0), name: name($0.text(0)), source: $0.text(1) == $0.text(2) ? UsageSource(rawValue: $0.text(1)) : nil,
                            counts: Self.counts($0, from: 4), sessions: $0.int(3))
            }
        }
        report.models = try items("model", name: Display.model)
        report.projects = try items("project") { $0.isEmpty ? "未知项目" : ($0 as NSString).lastPathComponent }
        report.accounts = try items("account") { $0.isEmpty ? "未知账号" : $0 }
        return report
    }

    func activity(filter: UsageFilter, now: Date, calendar: Calendar) throws -> Activity {
        var activity = Activity()
        let today = calendar.startOfDay(for: now)
        let (clause, values) = filter.clause(from: calendar.date(byAdding: .day, value: -371, to: today))
        for (date, counts) in try query("SELECT ts / 900 * 900, \(Self.sums) FROM events WHERE \(clause) GROUP BY 1", values, map: {
            (Date(timeIntervalSince1970: Double($0.int(0))), Self.counts($0, from: 1))
        }) { activity.days[calendar.startOfDay(for: date), default: TokenCounts()] += counts }

        var run = 0, previous: Date?
        for day in activity.days.keys.sorted() {
            run = previous.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) } == day ? run + 1 : 1
            activity.longestStreak = max(activity.longestStreak, run)
            previous = day
        }
        // 今天还没开始用，不算断。
        if let last = previous, let yesterday = calendar.date(byAdding: .day, value: -1, to: today), last >= yesterday { activity.currentStreak = run }
        return activity
    }

    func csv(calendar: Calendar) throws -> String {
        struct Key: Hashable, Comparable {
            var parts: [String]
            static func < (a: Key, b: Key) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
        }
        var totals: [Key: TokenCounts] = [:]
        let rows = try query("SELECT ts / 900 * 900, source, model, project, account, \(Self.sums) FROM events GROUP BY 1, 2, 3, 4, 5") {
            (Date(timeIntervalSince1970: Double($0.int(0))), [$0.text(1), $0.text(2), $0.text(3), $0.text(4)], Self.counts($0, from: 5))
        }
        for (date, names, counts) in rows {
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            totals[Key(parts: [String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)] + names), default: TokenCounts()] += counts
        }
        func quote(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let body = totals.sorted { $0.key < $1.key }.map { key, c in
            (key.parts.map(quote) + [c.input, c.output, c.cacheRead, c.cacheWrite, c.reasoning, c.messages].map(String.init)
                + [c.unpriced > 0 ? "" : String(format: "%.4f", c.cost)]).joined(separator: ",")
        }
        return "\u{FEFF}" + (["日期,来源,模型,项目,账号,输入,输出,缓存读取,缓存写入,其中推理,回复数,API 估算（美元）"] + body).joined(separator: "\r\n") + "\r\n"
    }
}
