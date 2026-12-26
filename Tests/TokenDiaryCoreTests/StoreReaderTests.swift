import Foundation
import SQLite3
import Testing
@testable import TokenDiaryCore

/// 拼 protobuf 测试数据用的最小编码器。
private enum Proto {
    static func varint(_ value: Int) -> [UInt8] {
        var value = UInt64(value), bytes: [UInt8] = []
        repeat { bytes.append(UInt8(value & 0x7F) | (value > 0x7F ? 0x80 : 0)); value >>= 7 } while value > 0
        return bytes
    }
    static func number(_ field: Int, _ value: Int) -> [UInt8] { varint(field << 3) + varint(value) }
    static func bytes(_ field: Int, _ value: [UInt8]) -> [UInt8] { varint(field << 3 | 2) + varint(value.count) + value }
    static func text(_ field: Int, _ value: String) -> [UInt8] { bytes(field, Array(value.utf8)) }
}

private func hex(_ bytes: [UInt8]) -> String { "X'" + bytes.map { String(format: "%02x", $0) }.joined() + "'" }

private func run(_ sql: String, in url: URL) throws {
    var handle: OpaquePointer?
    defer { sqlite3_close(handle) }
    try #require(sqlite3_open(url.path, &handle) == SQLITE_OK)
    try #require(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK, "\(String(cString: sqlite3_errmsg(handle)))")
}

private func call(_ response: String, step: Int, session: String, input: Int = 100, output: Int = 50, cached: Int = 1_000) -> [UInt8] {
    let usage = Proto.number(2, input) + Proto.number(3, output) + Proto.number(5, cached) + Proto.number(9, 30) + Proto.text(11, response)
    let attribute = Proto.text(1, "cascade_id") + Proto.text(2, session)
    let chat = Proto.bytes(4, usage) + Proto.text(19, "gemini-4-hydrogen-tiered-high") + Proto.bytes(20, attribute) + Proto.text(21, "Gemini 4 Hydrogen (High)")
    return Proto.bytes(1, chat) + Proto.bytes(2, Proto.varint(step))
}

private func conversation(_ calls: [[UInt8]], at url: URL) throws {
    let folder = Proto.bytes(1, Proto.text(1, "file:///demo/my%20app"))
    var sql = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER);
        CREATE TABLE steps (idx INTEGER PRIMARY KEY, metadata BLOB);
        CREATE TABLE trajectory_metadata_blob (id TEXT, data BLOB);
        INSERT INTO trajectory_metadata_blob VALUES ('main', \(hex(folder)));
        """
    for (index, call) in calls.enumerated() {
        sql += "INSERT INTO gen_metadata VALUES (\(index), \(hex(call)), 0);"
        sql += "INSERT INTO steps VALUES (\(index), \(hex(Proto.bytes(1, Proto.number(1, 1_797_760_800 + index)))));"
    }
    try run(sql + "PRAGMA wal_checkpoint(TRUNCATE);", in: url)
    // agy 正常退出后没有 -wal 文件；系统自带的 SQLite 会留下空的，删掉才和真实情况一致。
    for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
}

@Suite struct StoreReaderTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("TokenDiaryStores-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func antigravityForksAreCountedOnce() async throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let shared = [call("a", step: 0, session: "s1"), call("b", step: 1, session: "s1")]
        try conversation(shared, at: folder.appendingPathComponent("s1.db"))
        try conversation(shared + [call("c", step: 2, session: "s2")], at: folder.appendingPathComponent("s2.db"))
        let engine = try UsageEngine(storage: nil, roots: [.init(source: .antigravity, url: folder)])
        #expect(try await engine.scan() == 3)
        let report = try await engine.report(range: .all)
        #expect(report.total.input == 300 && report.total.output == 150 && report.total.cacheRead == 3_000 && report.total.reasoning == 90)
        #expect(report.sessions == 2)
        #expect(report.models.map(\.name) == ["Gemini 4 Hydrogen"])
        #expect(report.projects.map(\.name) == ["my app"])
        #expect(try await engine.accounts().map(\.label) == ["Antigravity"])
        #expect(report.total.unpriced == 0)
        #expect(try await engine.scan() == 0)
    }

    @Test func antigravityPicksUpNewAndGrowingCalls() async throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("s1.db")
        try conversation([call("a", step: 0, session: "s1", output: 5)], at: file)
        let engine = try UsageEngine(storage: nil, roots: [.init(source: .antigravity, url: folder)])
        try await engine.scan()
        try run("""
            UPDATE gen_metadata SET data = \(hex(call("a", step: 0, session: "s1", output: 80))) WHERE idx = 0;
            INSERT INTO gen_metadata VALUES (1, \(hex(call("b", step: 7, session: "s1", output: 1))), 0);
            """, in: file)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
        try await engine.scan()
        let total = try await engine.report(range: .all).total
        #expect(total.output == 81 && total.messages == 2)
    }

    @Test func openCodeAddsReasoningAndSkipsCopies() async throws {
        let folder = try folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let data = #"{"time":{"created":1797760800000},"model":{"id":"deepseek-v4.1-flash","providerID":"opencode-go"},"tokens":{"input":10,"output":20,"reasoning":5,"cache":{"read":300,"write":0}}}"#
        try run("""
            CREATE TABLE session_v2 (id TEXT, directory TEXT); INSERT INTO session_v2 VALUES ('s1', '/demo/api');
            CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);
            INSERT INTO session_message VALUES ('m1', 's1', 'assistant', 1, 1, '\(data)'), ('m2', 's1', 'assistant', 1, 2, '\(data)'), ('m3', 's1', 'user', 1, 3, '{"text":"hi"}');
            """, in: folder.appendingPathComponent("opencode.db"))
        let engine = try UsageEngine(storage: nil, roots: [.init(source: .opencode, url: folder)])
        #expect(try await engine.scan() == 1)
        let report = try await engine.report(range: .all)
        #expect(report.total.output == 25 && report.total.cacheRead == 300)
        #expect(report.models.map(\.name) == ["DeepSeek V4.1 Flash"] && report.projects.map(\.name) == ["api"])
    }

    @Test func coworkSessionsAreReadWithoutScanningTaskFolders() async throws {
        let base = try folder(); defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("local-agent-mode-sessions")
        let logs = root.appendingPathComponent("account/org/local_1/.claude/projects/p"), other = root.appendingPathComponent("account/org/local_1/outputs")
        for url in [logs, other] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        func line(_ id: String) -> Data {
            Data((#"{"timestamp":"2026-12-20T02:00:00Z","cwd":"/sessions/x","message":{"id":"\#(id)","model":"claude-opus-5-6","usage":{"input_tokens":1,"output_tokens":2}}}"# + "\n").utf8)
        }
        try line("m1").write(to: logs.appendingPathComponent("a.jsonl"))
        try line("m2").write(to: other.appendingPathComponent("b.jsonl"))
        let engine = try UsageEngine(storage: nil, roots: [.init(source: .claude, url: root)])
        #expect(try await engine.scan() == 1)
        #expect(try await engine.report(range: .all).projects.map(\.name) == ["Cowork"])
    }

    @Test func antigravityModelNames() {
        #expect(StoreReader.model(id: "gemini-4-neon-control", name: nil) == "gemini-4-neon")
        #expect(StoreReader.model(id: nil, name: "Gemini 4 Neon (Medium)") == "gemini-4-neon")
        #expect(StoreReader.model(id: "claude-opus-4-6-thinking", name: nil) == "claude-opus-4-6")
        #expect(StoreReader.model(id: nil, name: nil) == "unknown")
    }

    @Test func antigravityQuotaKeepsGroupsInUse() throws {
        let json = #"{"response":{"groups":[{"displayName":"Gemini Models","buckets":[{"displayName":"Weekly Limit Remaining","remainingFraction":0.9,"resetTime":"2026-12-31T00:00:00Z"},{"displayName":"Five Hour Limit Remaining","remainingFraction":0.5,"resetTime":"2026-12-26T00:00:00Z"}]},{"displayName":"Claude and GPT models","buckets":[{"displayName":"Weekly Limit Remaining","remainingFraction":1}]}]}}"#
        let windows = try QuotaParser.antigravity(Data(json.utf8)).windows
        #expect(windows.map(\.label) == ["Gemini · 5 小时", "Gemini · 7 天"])
        #expect(windows.map { $0.remaining.rounded() } == [50, 90])
        #expect(throws: UsageError.self) { try QuotaParser.antigravity(Data("{}".utf8)) }
    }

    @Test func brokenProtoStopsQuietly() {
        #expect(ProtoMessage(Data([0x0A, 0xFF])).fields.isEmpty)
        #expect(ProtoMessage(Data([0x08, 0x01, 0x12, 0x7F, 0x00])).number(1) == 1)
        #expect(ProtoMessage(Data()).text(1) == nil)
    }
}
