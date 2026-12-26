import Foundation

/// 把会话存在 SQLite 里的工具。只读打开，`offset` 是下次从哪里接着读。
enum StoreReader {
    typealias Result = (events: [UsageEvent], offset: Int)

    static func read(_ url: URL, source: UsageSource, from offset: Int) throws -> Result {
        let database = try Database(reading: url)
        return source == .opencode ? try openCode(database, from: offset) : try antigravity(database, name: url.deletingPathExtension().lastPathComponent, from: offset)
    }

    // MARK: Antigravity（应用、agy、IDE）

    /// 每个会话一个库，`gen_metadata` 每次模型调用一行。字段号是逆向得到的：
    /// 1 = 调用（4 用量、19 模型、20 属性、21 显示名），2 = 对应的步骤；用量里 2 输入、3 输出（含思考）、4 缓存写入、5 缓存读取、9 思考、11 回复 ID。
    private static func antigravity(_ database: Database, name: String, from offset: Int) throws -> Result {
        let last = try database.query("SELECT MAX(idx) FROM gen_metadata") { $0.int(0) }.first ?? 0
        // 回退过的会话序号会变小，从头读。
        let start = offset > last ? 0 : offset
        let folder = try database.query("SELECT data FROM trajectory_metadata_blob") { $0.data(0) }
            .lazy.compactMap { ProtoMessage($0).message(1)?.text(1) }.first
            .flatMap { URL(string: $0)?.path } ?? ""
        var events: [UsageEvent] = []
        for row in try database.query("SELECT idx, data FROM gen_metadata WHERE idx >= ? ORDER BY idx", [start], map: { ($0.int(0), $0.data(1)) }) {
            let root = ProtoMessage(row.1)
            guard let call = root.message(1), let usage = call.message(4) else { continue }
            let output = usage.number(3) ?? 0
            let counts = TokenCounts(input: usage.number(2) ?? 0, output: output, cacheRead: usage.number(5) ?? 0, cacheWrite: usage.number(4) ?? 0,
                                     reasoning: min(output, usage.number(9) ?? 0), messages: 1)
            guard counts.total() > 0 else { continue }
            var date = call.message(9)?.date(4)
            if date == nil, let step = root.firstNumber(2) {
                // 对应的步骤可能已被删掉，用它前面最近一步的时间。
                date = try database.query("SELECT metadata FROM steps WHERE idx <= ? ORDER BY idx DESC LIMIT 8", [step]) { $0.data(0) }
                    .lazy.compactMap { ProtoMessage($0).date(1) }.first
            }
            guard let date else { continue }
            let attributes = Dictionary(call.messages(20).compactMap { pair in pair.text(1).flatMap { key in pair.text(2).map { (key, $0) } } }, uniquingKeysWith: { a, _ in a })
            // 分叉的会话会整段复制历史，只有回复 ID 在所有库里唯一；所属会话以记录里写的原始会话为准。
            let session = attributes["cascade_id"] ?? name
            events.append(UsageEvent(key: "antigravity:" + (usage.text(11) ?? "\(session):\(row.0)"), date: date, source: .antigravity,
                                     model: model(id: call.text(19), name: call.text(21)), directory: folder, session: session,
                                     account: UsageSource.antigravity.rawValue, counts: counts))
        }
        return (events, max(0, last - 3)) // 最后几行可能还在写，下次再看一遍
    }

    /// gemini-4-hydrogen-tiered-high、Gemini 4 Hydrogen (High) → gemini-4-hydrogen
    static func model(id: String?, name: String?) -> String {
        let slug = name?.replacing(/\s*\(.*\)$/, with: "").lowercased().replacing(" ", with: "-")
        guard let raw = id ?? slug, !raw.isEmpty, !raw.hasPrefix("MODEL_") else { return "unknown" }
        return raw.replacing(/(-control|-tiered|-high|-medium|-low|-thinking)+$/, with: "")
    }

    // MARK: OpenCode

    private static func openCode(_ database: Database, from offset: Int) throws -> Result {
        let tables = Set(try database.query("SELECT name FROM sqlite_master WHERE type = 'table'") { $0.text(0) })
        var events: [UsageEvent] = [], latest = offset
        // 新版是 session_message / session_v2，旧版是 message / session。
        for (messages, sessions) in [("session_message", "session_v2"), ("message", "session")] where tables.isSuperset(of: [messages, sessions]) {
            let rows = try database.query("""
                SELECT m.session_id, m.time_updated, CAST(m.data AS TEXT), s.directory FROM \(messages) m LEFT JOIN \(sessions) s ON s.id = m.session_id
                WHERE m.time_updated >= ? ORDER BY m.time_updated
                """, [offset]) { ($0.text(0), $0.int(1), $0.text(2), $0.text(3)) }
            for (session, updated, text, directory) in rows {
                latest = max(latest, updated)
                guard let data = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any], data["role"] as? String ?? "assistant" == "assistant",
                      let tokens = data["tokens"] as? [String: Any],
                      let created = (data["time"] as? [String: Any])?["created"] as? NSNumber else { continue }
                let cache = tokens["cache"] as? [String: Any], reasoning = LogParser.int(tokens["reasoning"])
                let counts = TokenCounts(input: LogParser.int(tokens["input"]), output: LogParser.int(tokens["output"]) + reasoning,
                                         cacheRead: LogParser.int(cache?["read"]), cacheWrite: LogParser.int(cache?["write"]), reasoning: reasoning, messages: 1)
                guard counts.total() > 0 else { continue }
                let id = data["modelID"] as? String ?? (data["model"] as? [String: Any])?["id"] as? String ?? "unknown"
                let model = id.split(separator: "/").last.map(String.init) ?? id
                // 复制会话时消息会换 ID，创建时间不变。
                events.append(UsageEvent(key: "opencode:\(created.int64Value):\(model)", date: Date(timeIntervalSince1970: created.doubleValue / 1000), source: .opencode,
                                         model: model, directory: directory, session: session, account: UsageSource.opencode.rawValue, counts: counts))
            }
        }
        return (events, latest)
    }
}
