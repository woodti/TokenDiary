import Foundation

public struct Account: Identifiable, Equatable, Sendable {
    public var id: String
    public var source: UsageSource
    public var label: String
}

/// Claude 的日志不写账号。桌面版把会话按账号分目录存放，可以准确对应；
/// 终端里的会话只能从“应用开始看到这个登录账号”起算，更早的记为未知，不猜。
struct ClaudeAccounts {
    var sessionsFolder: URL
    private(set) var bySession: [String: String] = [:]
    private var read: Set<String> = []

    init(sessionsFolder: URL) { self.sessionsFolder = sessionsFolder }

    static var defaultSessionsFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
    }

    /// 目录结构：<账号>/<组织>/local_<会话>.json
    mutating func reload() {
        guard let files = FileManager.default.enumerator(at: sessionsFolder, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in files where url.pathExtension == "json" && !read.contains(url.path) {
            guard let data = try? Data(contentsOf: url), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let account = url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
            let sessions = ["cliSessionId", "lastAssistantCliSessionId"].compactMap { root[$0] as? String }
            sessions.forEach { bySession[$0] = account }
            if !sessions.isEmpty { read.insert(url.path) }
        }
    }

    /// 只取账号 ID 和邮箱作显示名，不碰任何凭证。
    static func login(home: URL) -> (id: String, label: String)? {
        let isDefault = home.standardizedFileURL == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude").standardizedFileURL
        let file = isDefault ? home.deletingLastPathComponent().appendingPathComponent(".claude.json") : home.appendingPathComponent(".claude.json")
        guard let data = try? Data(contentsOf: file), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = root["oauthAccount"] as? [String: Any], let id = account["accountUuid"] as? String else { return nil }
        return (id, account["emailAddress"] as? String ?? "")
    }
}
