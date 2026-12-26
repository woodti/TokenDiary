import Foundation

/// 向正在运行的 Antigravity 或 agy 询问剩余额度。只连本机 127.0.0.1，不读登录凭证。
public enum AntigravityClient {
    struct Hub: Decodable { var pid: Int32, httpPort: Int, csrfToken: String }

    /// 没有在运行时返回 nil。
    public static func fetch() async throws -> QuotaSnapshot? {
        let hubs = running()
        guard !hubs.isEmpty else { return nil }
        for hub in hubs {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(hub.httpPort)/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary")!, timeoutInterval: 4)
            request.httpMethod = "POST"
            request.httpBody = Data("{}".utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
            request.setValue(hub.csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
            guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
                  let snapshot = try? QuotaParser.antigravity(data) else { continue }
            return snapshot
        }
        throw UsageError("Antigravity 正在运行，但没有读到额度")
    }

    /// 不走系统代理，也不留缓存。
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()

    private static func running() -> [Hub] {
        var hubs: [Hub] = []
        for home in UsageEngine.antigravityHomes() {
            let folder = home.appendingPathComponent("daemon")
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.lastPathComponent.hasPrefix("hub_") && file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file), let hub = try? JSONDecoder().decode(Hub.self, from: data) else { continue }
                if hub.pid > 0, (1...65535).contains(hub.httpPort), kill(hub.pid, 0) == 0 { hubs.append(hub) }
            }
        }
        return hubs
    }
}

extension QuotaParser {
    static func antigravity(_ data: Data, now: Date = Date()) throws -> QuotaSnapshot {
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let groups = ((root["response"] as? [String: Any]) ?? root)["groups"] as? [[String: Any]] ?? []
        var windows: [(order: Int, window: QuotaWindow)] = []
        for group in groups {
            let name = (group["displayName"] as? String ?? "").replacing(/(?i)\s*models$/, with: "").replacing(" and ", with: " 和 ")
            for bucket in group["buckets"] as? [[String: Any]] ?? [] {
                let nested = bucket["remaining"] as? [String: Any]
                guard let remaining = (bucket["remainingFraction"] ?? nested?["remainingFraction"]) as? NSNumber else { continue }
                let raw = bucket["displayName"] as? String ?? bucket["bucketId"] as? String ?? ""
                let label = raw.localizedCaseInsensitiveContains("week") ? "7 天" : raw.localizedCaseInsensitiveContains("hour") ? "5 小时" : raw
                let reset = LogParser.date(bucket["resetTime"] ?? nested?["resetTime"])
                let window = QuotaWindow(id: "\(name).\(label)", label: name.isEmpty ? label : "\(name) · \(label)", usedPercent: (1 - remaining.doubleValue) * 100, resetsAt: reset)
                windows.append((label == "5 小时" ? 0 : 1, window))
            }
        }
        guard !windows.isEmpty else { throw UsageError("Antigravity 没有返回额度") }
        // 没有重置时间说明这组模型还没用过，都没用过时才列出来。
        let used = windows.filter { $0.window.resetsAt != nil }
        return QuotaSnapshot(id: "antigravity", name: "Antigravity", observedAt: now,
                             windows: (used.isEmpty ? windows : used).sorted { $0.order < $1.order }.map(\.window))
    }
}
