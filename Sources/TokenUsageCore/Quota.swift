import Foundation

public struct QuotaWindow: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var usedPercent: Double
    public var resetsAt: Date?
    public var remaining: Double { max(0, min(100, 100 - usedPercent)) }
    public init(id: String, label: String, usedPercent: Double, resetsAt: Date? = nil) {
        self.id = id; self.label = label; self.usedPercent = usedPercent; self.resetsAt = resetsAt
    }
    public func expired(at now: Date) -> Bool { resetsAt.map { $0 <= now } ?? false }
}

public struct QuotaSnapshot: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var observedAt: Date
    public var windows: [QuotaWindow]
    public var planType: String?
    public init(id: String, name: String, observedAt: Date = Date(), windows: [QuotaWindow], planType: String? = nil) {
        self.id = id; self.name = name; self.observedAt = observedAt; self.windows = windows; self.planType = planType
    }
    /// 太久没更新的额度不能当成现在的额度。
    public func stale(at now: Date) -> Bool { now.timeIntervalSince(observedAt) > 15 * 60 || observedAt > now.addingTimeInterval(60) }
    public func lowestRemaining(at now: Date) -> Double? {
        stale(at: now) ? nil : windows.filter { !$0.expired(at: now) }.map(\.remaining).min()
    }
}

public struct QuotaSample: Identifiable, Equatable, Sendable {
    public var provider: String
    public var window: String
    public var label: String
    public var date: Date
    public var remaining: Double
    public var id: String { "\(provider).\(window).\(date.timeIntervalSince1970)" }
}

public enum QuotaParser {
    public static func codex(_ data: Data, now: Date = Date()) throws -> QuotaSnapshot {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw UsageError("Codex 返回了无法识别的数据") }
        guard root["error"] == nil else { throw UsageError("读不到 Codex 额度，请确认已用 ChatGPT 账户登录 Codex") }
        let result = root["result"] as? [String: Any] ?? root
        let single = result["rateLimits"] as? [String: Any]
        let buckets: [(key: String, value: [String: Any])]
        if let all = result["rateLimitsByLimitId"] as? [String: [String: Any]], !all.isEmpty {
            buckets = all.sorted { ($0.key == "codex" ? 0 : 1, $0.key) < ($1.key == "codex" ? 0 : 1, $1.key) }
        } else if let single { buckets = [("codex", single)] }
        else { throw UsageError("当前 Codex 账户没有订阅额度（API Key 登录时没有）") }

        let windows = buckets.flatMap { key, bucket in
            ["primary", "secondary"].compactMap { slot -> QuotaWindow? in
                guard let window = bucket[slot] as? [String: Any], let used = number(window["usedPercent"]) else { return nil }
                let prefix = buckets.count > 1 ? (bucket["limitName"] as? String ?? key) + " · " : ""
                return QuotaWindow(id: "\(key).\(slot)", label: prefix + duration(number(window["windowDurationMins"]), slot: slot),
                                   usedPercent: used, resetsAt: number(window["resetsAt"]).map(Date.init(timeIntervalSince1970:)))
            }
        }
        guard !windows.isEmpty else { throw UsageError("当前 Codex 账户没有可显示的额度") }
        return QuotaSnapshot(id: "codex", name: "Codex", observedAt: now, windows: windows,
                             planType: single?["planType"] as? String ?? buckets.compactMap { $0.value["planType"] as? String }.first)
    }

    /// Claude Code 传给状态栏命令的 JSON。只取额度字段，其余内容不保存。
    public static func claude(_ data: Data, now: Date = Date()) throws -> QuotaSnapshot {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw UsageError("Claude 数据格式无效") }
        let limits = root["rate_limits"] as? [String: Any] ?? [:]
        let windows = [("five_hour", "5 小时"), ("seven_day", "7 天"), ("spend_limit", "支出上限")].compactMap { key, label -> QuotaWindow? in
            guard let window = limits[key] as? [String: Any], let used = number(window["used_percentage"]) else { return nil }
            return QuotaWindow(id: key, label: label, usedPercent: used, resetsAt: number(window["resets_at"]).map(Date.init(timeIntervalSince1970:)))
        }
        return QuotaSnapshot(id: "claude", name: "Claude Code", observedAt: now, windows: windows)
    }

    public static func decode(_ data: Data) throws -> QuotaSnapshot {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let value = try decoder.decode(QuotaSnapshot.self, from: data)
        guard !value.id.isEmpty, !value.name.isEmpty, value.windows.count <= 20,
              Set(value.windows.map(\.id)).count == value.windows.count,
              value.windows.allSatisfy({ $0.usedPercent.isFinite && !$0.id.isEmpty }) else { throw UsageError("额度文件内容无效") }
        return value
    }

    public static func encode(_ snapshot: QuotaSnapshot) throws -> Data {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(snapshot)
    }

    private static func duration(_ minutes: Double?, slot: String) -> String {
        guard let minutes, minutes >= 1 else { return slot == "primary" ? "主要额度" : "次要额度" }
        let m = Int(minutes)
        return m % 1440 == 0 ? "\(m / 1440) 天" : m % 60 == 0 ? "\(m / 60) 小时" : "\(m) 分钟"
    }

    private static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }
}
