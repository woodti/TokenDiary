import Foundation

public enum UsageSource: String, Codable, CaseIterable, Sendable, Identifiable {
    case claude, codex, antigravity, opencode
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .opencode: "OpenCode"
        }
    }
}

/// `input` 不含缓存；`output` 已包含推理部分，所以总量 = input + output + cacheRead + cacheWrite。
public struct TokenCounts: Equatable, Sendable {
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    /// `cacheWrite` 里保存 1 小时的那部分，单价更高。
    public var cacheWriteLong = 0
    public var reasoning = 0
    public var messages = 0
    /// 按 API 价格折算的美元。
    public var cost = 0.0
    /// 价格表里没有、因此没算进 `cost` 的 token。
    public var unpriced = 0

    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0, cacheWriteLong: Int = 0,
                reasoning: Int = 0, messages: Int = 0, cost: Double = 0, unpriced: Int = 0) {
        self.input = input; self.output = output; self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite; self.cacheWriteLong = cacheWriteLong; self.reasoning = reasoning
        self.messages = messages; self.cost = cost; self.unpriced = unpriced
    }

    public func total(includingCacheReads: Bool = true) -> Int {
        input + output + cacheWrite + (includingCacheReads ? cacheRead : 0)
    }

    /// 输入侧有多少来自缓存，没有输入时为 nil。
    public var cacheHitRate: Double? {
        let all = input + cacheRead + cacheWrite
        return all > 0 ? Double(cacheRead) / Double(all) : nil
    }

    public static func += (lhs: inout TokenCounts, rhs: TokenCounts) {
        lhs.input += rhs.input; lhs.output += rhs.output; lhs.cacheRead += rhs.cacheRead
        lhs.cacheWrite += rhs.cacheWrite; lhs.cacheWriteLong += rhs.cacheWriteLong
        lhs.reasoning += rhs.reasoning; lhs.messages += rhs.messages; lhs.cost += rhs.cost; lhs.unpriced += rhs.unpriced
    }
}

/// 一次模型回复。`key` 在所有日志里唯一，用来去重。
public struct UsageEvent: Equatable, Sendable {
    public var key: String
    public var date: Date
    public var source: UsageSource
    public var model: String
    public var directory: String
    public var session: String
    /// 日志里直接写明的账号；没有时为空，由 UsageEngine 补。
    public var account: String
    public var counts: TokenCounts

    public init(key: String, date: Date, source: UsageSource, model: String, directory: String = "", session: String = "",
                account: String = "", counts: TokenCounts) {
        self.key = key; self.date = date; self.source = source; self.model = model
        self.directory = directory; self.session = session; self.account = account; self.counts = counts
    }
}

public struct UsageError: LocalizedError, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum Display {
    /// 中文习惯的短数字：9,876 / 12.3 万 / 1.20 亿
    public static func tokens(_ value: Int) -> String {
        let v = Double(value)
        switch abs(v) {
        case ..<10_000: return value.formatted(.number.locale(Locale(identifier: "zh_CN")))
        case ..<99_995_000: return short(v / 10_000) + " 万"
        default: return short(v / 100_000_000) + " 亿"
        }
    }

    private static func short(_ value: Double) -> String {
        let digits = value < 10 ? 2 : value < 100 ? 1 : 0
        return value.formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: "zh_CN")))
    }

    public static func dollars(_ value: Double) -> String {
        "$" + value.formatted(.number.precision(.fractionLength(value < 100 ? 2 : 0)).locale(Locale(identifier: "en_US")))
    }

    /// claude-opus-5-6 → Opus 5.6；其他模型保留原名。
    public static func model(_ raw: String) -> String {
        if raw.hasPrefix("gpt-") { return "GPT-" + raw.dropFirst(4).split(separator: "-").map(\.capitalized).joined(separator: " ") }
        if raw.hasPrefix("gemini-") { return raw.split(separator: "-").map(\.capitalized).joined(separator: " ") }
        if raw.hasPrefix("deepseek-") { return "DeepSeek " + raw.dropFirst(9).split(separator: "-").map(\.capitalized).joined(separator: " ") }
        guard raw.hasPrefix("claude-") else { return raw == "unknown" ? "未知模型" : raw }
        var words: [String] = [], version: [String] = []
        for part in raw.dropFirst("claude-".count).split(separator: "-").map(String.init) {
            if part.allSatisfy(\.isNumber) {
                if part.count < 6 { version.append(part) } // 6 位以上是发布日期
            } else { words.append(part.capitalized) }
        }
        return (words + (version.isEmpty ? [] : [version.joined(separator: ".")])).joined(separator: " ")
    }

    public static func untilReset(_ date: Date, now: Date) -> String {
        let minutes = Int((date.timeIntervalSince(now) / 60).rounded(.up))
        if minutes <= 0 { return "已到重置时间，等待更新" }
        if minutes >= 1440 { return "\(minutes / 1440) 天 \(minutes % 1440 / 60) 小时后重置" }
        if minutes >= 60 { return "\(minutes / 60) 小时 \(minutes % 60) 分钟后重置" }
        return "\(minutes) 分钟后重置"
    }
}
