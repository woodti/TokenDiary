import Foundation

/// 应用自己的数据目录：usage.sqlite、claude.json（最近一次 Claude 额度）、Providers/（自定义额度来源）。
public struct Storage: Sendable {
    public var directory: URL
    public init(directory: URL) { self.directory = directory }

    public static let standard = Storage(directory: support.appendingPathComponent("TokenUsage", isDirectory: true))
    /// 前身 QuotaBar 的数据，只读取一次额度历史，不修改也不删除。
    public static let legacy = Storage(directory: support.appendingPathComponent("QuotaBar", isDirectory: true))
    private static var support: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }

    public var databaseURL: URL { directory.appendingPathComponent("usage.sqlite") }
    public var claudeURL: URL { directory.appendingPathComponent("claude.json") }
    public var providersURL: URL { directory.appendingPathComponent("Providers", isDirectory: true) }
    var historyURL: URL { directory.appendingPathComponent("history.json") }

    public func prepare() throws {
        try FileManager.default.createDirectory(at: providersURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    @discardableResult
    public func writeClaude(_ input: Data) throws -> QuotaSnapshot {
        let snapshot = try QuotaParser.claude(input)
        // 首次 API 响应前也会调用状态栏命令，这时没有额度，不能覆盖上一次的有效数据。
        if snapshot.windows.isEmpty { return snapshot }
        try prepare()
        try QuotaParser.encode(snapshot).write(to: claudeURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: claudeURL.path)
        return snapshot
    }

    /// Claude 额度加自定义来源。单个文件坏了只跳过它自己。
    public func localQuotas() -> [QuotaSnapshot] {
        var result: [QuotaSnapshot] = []
        if var claude = Self.readSnapshot(claudeURL) { claude.id = "claude"; claude.name = "Claude Code"; result.append(claude) }
        let files = (try? FileManager.default.contentsOfDirectory(at: providersURL, includingPropertiesForKeys: nil)) ?? []
        for file in files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.path < $1.path }).prefix(20) {
            if var custom = Self.readSnapshot(file) { custom.id = "custom:" + file.lastPathComponent; result.append(custom) }
        }
        return result
    }

    private static func readSnapshot(_ url: URL) -> QuotaSnapshot? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_000_000,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? QuotaParser.decode(data)
    }
}

/// 通过 Claude Code 官方的 statusLine 命令接收额度。只有用户点了接入才会改设置，并且先备份。
public enum ClaudeBridge {
    public enum Status: Sendable { case notConnected, connected, movedAway }
    static let flag = "--claude-statusline"

    public static var settingsURL: URL {
        let home = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        return home.appendingPathComponent("settings.json")
    }

    public static func status(executable: String, settingsURL: URL = settingsURL) -> Status {
        guard let data = try? Data(contentsOf: settingsURL),
              let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let command = (settings["statusLine"] as? [String: Any])?["command"] as? String,
              command.contains(flag) else { return .notConnected }
        return command.hasPrefix(quote(executable) + " ") ? .connected : .movedAway
    }

    public static func connect(executable: String, settingsURL: URL = settingsURL) throws {
        guard status(executable: executable, settingsURL: settingsURL) != .connected else { return }
        try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var settings: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: settingsURL.path) {
            let original = try Data(contentsOf: settingsURL)
            guard let parsed = try? JSONSerialization.jsonObject(with: original) as? [String: Any] else { throw UsageError("Claude 设置文件格式无效，没有改动") }
            settings = parsed
            let backup = settingsURL.appendingPathExtension("tokenusage-backup-\(UUID().uuidString)")
            try original.write(to: backup, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        }
        var line = settings["statusLine"] as? [String: Any] ?? [:]
        if settings["statusLine"] != nil, line["type"] as? String != "command" { throw UsageError("现有的 Claude 状态栏不是命令类型，没有改动") }
        let previous = line["command"] as? String ?? ""
        var command = quote(executable) + " " + flag
        if let range = previous.range(of: flag) {
            command += previous[range.upperBound...] // 从 QuotaBar 或旧位置接手，保留它转发的原状态栏
        } else if !previous.isEmpty {
            command += " --forward " + quote(Data(previous.utf8).base64EncodedString())
        }
        line["type"] = "command"; line["command"] = command; settings["statusLine"] = line
        try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: settingsURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsURL.path)
    }

    /// 作为状态栏命令运行：存下额度，再把原始输入交给用户原来的状态栏命令。
    public static func runIfRequested(_ arguments: [String], storage: Storage = .standard) -> Bool {
        guard arguments.contains(flag) else { return false }
        let input = FileHandle.standardInput.readDataToEndOfFile()
        let snapshot = try? storage.writeClaude(input)
        if let index = arguments.firstIndex(of: "--forward"), arguments.indices.contains(index + 1),
           let bytes = Data(base64Encoded: arguments[index + 1]), let command = String(data: bytes, encoding: .utf8) {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            process.standardInput = pipe
            _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            guard (try? process.run()) != nil else { return true }
            try? pipe.fileHandleForWriting.write(contentsOf: input)
            try? pipe.fileHandleForWriting.close()
            process.waitUntilExit()
        } else if let snapshot, !snapshot.windows.isEmpty {
            print(snapshot.windows.map { "\($0.label)剩余 \(Int($0.remaining))%" }.joined(separator: " · "))
        }
        return true
    }

    static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
