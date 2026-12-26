import Foundation

/// 逐行读日志。只消费以换行结尾的完整行，正在写入的半行留到下次。
enum LineReader {
    static func read(_ url: URL, from offset: UInt64, containing needles: [String], chunk: Int = 4 << 20, body: (Data) -> Void) throws -> UInt64 {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        let patterns = needles.map { Array($0.utf8) }
        var consumed = offset
        var buffer = Data()
        while true {
            let finished = try autoreleasepool { () throws -> Bool in
                guard let data = try handle.read(upToCount: chunk), !data.isEmpty else { return true }
                buffer.append(data)
                var start = 0
                buffer.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    guard let base = raw.baseAddress else { return }
                    while start < raw.count, let hit = memchr(base + start, 10, raw.count - start) {
                        let end = base.distance(to: UnsafeRawPointer(hit))
                        let length = end - start
                        if patterns.contains(where: { memmem(base + start, length, $0, $0.count) != nil }) {
                            autoreleasepool { body(Data(bytes: base + start, count: length)) }
                        }
                        start = end + 1
                    }
                }
                consumed += UInt64(start)
                buffer = start < buffer.count ? Data(buffer.suffix(from: buffer.startIndex + start)) : Data()
                return false
            }
            if finished { return consumed }
        }
    }
}

/// 日志是增量读的，跨次读取需要接上的上下文存在这里。
struct ParserState: Codable, Equatable {
    var model: String?
    var directory: String?
    var session: String?
    var account: String?
    var previousTotal: Int?
}

enum LogParser {
    static func needles(for source: UsageSource) -> [String] {
        switch source {
        case .claude: ["\"usage\""]
        case .codex: ["\"token_count\"", "\"turn_context\"", "\"session_meta\""]
        case .antigravity, .opencode: [] // 见 StoreReader
        }
    }

    static func parse(_ line: Data, source: UsageSource, state: inout ParserState) -> UsageEvent? {
        guard let record = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return nil }
        return switch source {
        case .claude: claude(record)
        case .codex: codex(record, state: &state)
        case .antigravity, .opencode: nil
        }
    }

    /// 一条回复会按内容块写成多行，恢复会话时还会整段复制到新文件，所以靠消息 ID + 请求 ID 去重。
    private static func claude(_ record: [String: Any]) -> UsageEvent? {
        guard let message = record["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let date = date(record["timestamp"]) else { return nil }
        let model = message["model"] as? String ?? "unknown"
        guard model != "<synthetic>" else { return nil }
        let counts = TokenCounts(input: int(usage["input_tokens"]), output: int(usage["output_tokens"]),
                                 cacheRead: int(usage["cache_read_input_tokens"]),
                                 cacheWrite: int(usage["cache_creation_input_tokens"]),
                                 cacheWriteLong: int((usage["cache_creation"] as? [String: Any])?["ephemeral_1h_input_tokens"]), messages: 1)
        guard counts.total() > 0 else { return nil }
        let identity: String
        if let id = message["id"] as? String { identity = id + ":" + (record["requestId"] as? String ?? "") }
        else if let uuid = record["uuid"] as? String { identity = uuid }
        else { return nil }
        return UsageEvent(key: "claude:" + identity, date: date, source: .claude, model: model,
                          directory: record["cwd"] as? String ?? "", session: record["sessionId"] as? String ?? "", counts: counts)
    }

    private static func codex(_ record: [String: Any], state: inout ParserState) -> UsageEvent? {
        guard let payload = record["payload"] as? [String: Any] else { return nil }
        if let type = record["type"] as? String, type == "turn_context" || type == "session_meta" {
            state.model = payload["model"] as? String ?? state.model
            state.directory = payload["cwd"] as? String ?? state.directory
            if type == "session_meta" {
                state.session = payload["id"] as? String ?? state.session
                state.account = payload["creator_account_id"] as? String ?? state.account
            }
            return nil
        }
        guard payload["type"] as? String == "token_count",
              let info = payload["info"] as? [String: Any],
              let last = info["last_token_usage"] as? [String: Any],
              let stamp = record["timestamp"] as? String, let date = date(stamp) else { return nil }
        // Codex 会重复发送同一条 token_count，累计值变了才算一次新调用。
        let total = int((info["total_token_usage"] as? [String: Any])?["total_tokens"])
        guard total != state.previousTotal else { return nil }
        state.previousTotal = total
        let cached = int(last["cached_input_tokens"]), written = int(last["cache_write_input_tokens"])
        let input = int(last["input_tokens"]), output = int(last["output_tokens"])
        let counts = TokenCounts(input: max(0, input - cached - written), output: output, cacheRead: cached,
                                 cacheWrite: written, reasoning: int(last["reasoning_output_tokens"]), messages: 1)
        guard counts.total() > 0 else { return nil }
        // 分叉或恢复的会话会带着原时间戳重放旧事件。
        return UsageEvent(key: "codex:\(stamp):\(total):\(input):\(output)", date: date, source: .codex,
                          model: state.model ?? "unknown", directory: state.directory ?? "",
                          session: state.session ?? "", account: state.account ?? "", counts: counts)
    }

    static func int(_ value: Any?) -> Int {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return 0 }
        return max(0, number.intValue)
    }

    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let whole = Date.ISO8601FormatStyle()

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return (try? fractional.parse(text)) ?? (try? whole.parse(text))
    }
}

/// 把工作目录归到所属项目：优先 Git 仓库根目录，worktree 归回主仓库。
struct ProjectResolver {
    private var cache: [String: String] = [:]

    mutating func project(for directory: String) -> String {
        if let hit = cache[directory] { return hit }
        let result = Self.resolve(directory)
        cache[directory] = result
        return result
    }

    private static func resolve(_ directory: String) -> String {
        guard directory.hasPrefix("/") else { return directory }
        if let range = directory.range(of: "/.claude/worktrees/") { return resolve(String(directory[..<range.lowerBound])) }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var url = URL(fileURLWithPath: directory).standardizedFileURL
        while url.path != "/", url.path != home {
            let git = url.appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: git.path, isDirectory: &isDirectory) {
                if !isDirectory.boolValue, let text = try? String(contentsOf: git, encoding: .utf8),
                   text.hasPrefix("gitdir: /"), let end = text.range(of: "/.git/worktrees/") {
                    return String(text[text.index(text.startIndex, offsetBy: 8)..<end.lowerBound])
                }
                return url.path
            }
            url.deleteLastPathComponent()
        }
        return directory
    }
}
