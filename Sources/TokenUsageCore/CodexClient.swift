import Foundation

/// 短暂启动官方的 `codex app-server`，只读一次额度就退出。不创建会话，也不消耗 token。
public enum CodexClient {
    public static func executable(override: String = "") -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/codex" }
        let candidates = override.isEmpty ? path + [
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex", "\(home)/.local/bin/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
        ] : [override]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// 会阻塞当前线程，请在后台调用。
    public static func fetch(path: String = "", timeout: TimeInterval = 20) throws -> QuotaSnapshot {
        guard let executable = executable(override: path) else { throw UsageError("没有找到 Codex，可在设置里手动选择") }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["app-server"]
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        // 从访达启动时 PATH 很短，npm 装的 codex 会找不到 node。
        var environment = ProcessInfo.processInfo.environment
        let folder = (executable as NSString).deletingLastPathComponent
        environment["PATH"] = [folder, "/opt/homebrew/bin", "/usr/local/bin", environment["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
        process.environment = environment
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            let limit = Date().addingTimeInterval(0.3)
            while process.isRunning && Date() < limit { Thread.sleep(forTimeInterval: 0.01) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            try? output.fileHandleForReading.close()
        }

        let deadline = Date().addingTimeInterval(timeout)
        var buffer = Data()
        func send(_ object: [String: Any]) throws {
            do { try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: object) + [10]) }
            catch { throw UsageError("Codex 已退出，请检查版本和登录状态") }
        }
        func response(id: Int) throws -> Data {
            let descriptor = output.fileHandleForReading.fileDescriptor
            while Date() < deadline {
                while let newline = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<newline])
                    buffer.removeSubrange(...newline)
                    if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any], object["id"] as? Int == id { return line }
                }
                var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                let ready = poll(&poller, 1, 100)
                if ready < 0 && errno != EINTR { throw UsageError("Codex 连接中断") }
                guard ready > 0 else { continue }
                var bytes = [UInt8](repeating: 0, count: 8192)
                let count = Foundation.read(descriptor, &bytes, bytes.count)
                guard count > 0 else { throw UsageError("Codex 已退出，请检查版本和登录状态") }
                buffer.append(contentsOf: bytes.prefix(count))
                guard buffer.count < 2_000_000 else { throw UsageError("Codex 返回的数据过大") }
            }
            throw UsageError("Codex 响应超时，稍后会自动重试")
        }
        try send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "tokenusage", "title": "Token Usage", "version": "1"]]])
        let hello = try JSONSerialization.jsonObject(with: response(id: 1)) as? [String: Any]
        guard hello?["error"] == nil else { throw UsageError("Codex 初始化失败，请升级 Codex") }
        try send(["method": "initialized"])
        try send(["id": 2, "method": "account/rateLimits/read"])
        return try QuotaParser.codex(response(id: 2))
    }
}
