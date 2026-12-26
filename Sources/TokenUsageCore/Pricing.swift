import Foundation

/// 官方 API 标准价（美元 / 百万 token）。订阅用户并不按这个付费，只用来折算“相当于多少钱”。
/// 来源（2026-12-25 核对）：platform.claude.com/docs/en/about-claude/pricing、developers.openai.com/api/docs/pricing、
/// ai.google.dev/gemini-api/docs/pricing、api-docs.deepseek.com/quick_start/pricing
public enum Pricing {
    /// 改价格表时加一，已存的记录会自动重算。
    static let version = 2

    struct Rate {
        var input, output, cacheRead, cacheWrite, cacheWriteLong: Double
        /// 单次请求的输入（含缓存）超过这个数时，整次按 `long` 计价。
        var threshold = Int.max
        var long: [Double] = []
    }

    private static func claude(_ input: Double, _ output: Double, read: Double) -> Rate {
        Rate(input: input, output: output, cacheRead: read, cacheWrite: input * 1.25, cacheWriteLong: input * 2)
    }
    /// 新一代 GPT：超过 272K 输入后，输入侧 2 倍、输出 1.5 倍。
    private static func gpt(_ input: Double, _ output: Double, read: Double) -> Rate {
        Rate(input: input, output: output, cacheRead: read, cacheWrite: input * 1.25, cacheWriteLong: input * 2.5, threshold: 272_000,
             long: [input * 2, output * 1.5, read * 2, input * 2.5, input * 5])
    }
    private static func flat(_ input: Double, _ output: Double, read: Double) -> Rate {
        Rate(input: input, output: output, cacheRead: read, cacheWrite: input, cacheWriteLong: input)
    }

    private static let table: [String: Rate] = [
        "claude-fable-5-2": claude(8, 40, read: 0.2), "claude-mythos-5-2": claude(8, 40, read: 0.2),
        "claude-fable-5-1": claude(10, 50, read: 0.25), "claude-mythos-5-1": claude(10, 50, read: 0.25),
        "claude-fable-5": claude(10, 50, read: 1), "claude-mythos-5": claude(10, 50, read: 1),
        "claude-opus-5-6": claude(4, 20, read: 0.2), "claude-opus-5-5": claude(4, 20, read: 0.2),
        "claude-opus-5": claude(5, 25, read: 0.5), "claude-opus-4-8": claude(5, 25, read: 0.5),
        "claude-opus-4-7": claude(5, 25, read: 0.5), "claude-opus-4-6": claude(5, 25, read: 0.5),
        "claude-opus-4-5": claude(5, 25, read: 0.5), "claude-opus-4-1": claude(15, 75, read: 1.5), "claude-opus-4": claude(15, 75, read: 1.5),
        "claude-sonnet-5-6": claude(2, 10, read: 0.1), "claude-sonnet-5-5": claude(2, 10, read: 0.1), "claude-sonnet-5": claude(2, 10, read: 0.2),
        "claude-sonnet-4-6": claude(3, 15, read: 0.3), "claude-sonnet-4-5": claude(3, 15, read: 0.3), "claude-sonnet-4": claude(3, 15, read: 0.3),
        "claude-haiku-5-5": Rate(input: 0.1, output: 0.5, cacheRead: 0.01, cacheWrite: 0.125, cacheWriteLong: 0.2,
                                 threshold: 100_000, long: [0.5, 2.5, 0.05, 0.625, 1]),
        "claude-haiku-4-5": claude(1, 5, read: 0.1),
        "gpt-6.3-astra": gpt(8, 40, read: 0.4), "gpt-6.2-astra": gpt(8, 40, read: 0.4), "gpt-6-astra": gpt(10, 50, read: 1),
        "gpt-6.2-sol": gpt(2, 10, read: 0.1), "gpt-6.1-sol": gpt(2, 10, read: 0.1), "gpt-6-sol": gpt(2, 10, read: 0.2),
        "gpt-6.1-terra": gpt(1, 5, read: 0.05), "gpt-6-luna": gpt(0.1, 0.5, read: 0.01),
        "gpt-5.6-sol": gpt(5, 30, read: 0.5), "gpt-5.6-terra": gpt(2, 12, read: 0.2), "gpt-5.6-luna": gpt(0.2, 1.2, read: 0.02),
        "gpt-5.5": gpt(5, 30, read: 0.5), "gpt-5.4": gpt(2.5, 15, read: 0.25), "gpt-5.4-mini": flat(0.75, 4.5, read: 0.075),
        "gpt-5.4-nano": flat(0.2, 1.25, read: 0.02), "gpt-5.3-codex": flat(1.75, 14, read: 0.175),
        "gpt-5.2": flat(1.75, 14, read: 0.175), "gpt-5.1": flat(1.25, 10, read: 0.125),
        // Gemini 4 的缓存写入到 2027-01-12 才单独收费，在那之前按普通输入算。
        "gemini-4-carbon": flat(4, 20, read: 0.2), "gemini-4-neon": flat(3, 15, read: 0.15), "gemini-4-hydrogen": flat(1.5, 7.5, read: 0.075),
        "gemini-helium": flat(1.5, 7.5, read: 0.075), "gemini-4-helium": flat(1.5, 7.5, read: 0.075),
        "gemini-3.1-pro": gemini31Pro, "gemini-3.1-pro-preview": gemini31Pro,
        "gemini-3.5-flash-lite": flat(0.3, 2.5, read: 0.03), "gemini-3.1-flash-lite": flat(0.25, 1.5, read: 0.025),
        // 高峰价，非高峰时段减半。
        "deepseek-v4.1-flash": flat(0.3, 1.2, read: 0.006), "deepseek-flash": flat(0.3, 1.2, read: 0.006), "deepseek-v4-pro": flat(1.32, 3.96, read: 0.044),
    ]
    private static let gemini31Pro = Rate(input: 2, output: 12, cacheRead: 0.2, cacheWrite: 2, cacheWriteLong: 2, threshold: 200_000, long: [4, 18, 0.4, 4, 4])

    /// 价格表里没有的模型返回 nil，绝不当成免费。
    public static func cost(model: String, counts c: TokenCounts) -> Double? {
        // claude-haiku-4-5-20251001 → claude-haiku-4-5
        let name = model.replacing(/-20\d{6}$/, with: "")
        guard let rate = table[name] else { return nil }
        let prompt = c.input + c.cacheRead + c.cacheWrite
        let r = prompt > rate.threshold ? rate.long : [rate.input, rate.output, rate.cacheRead, rate.cacheWrite, rate.cacheWriteLong]
        let short = Double(c.input) * r[0] + Double(c.output) * r[1] + Double(c.cacheRead) * r[2]
        let writes = Double(c.cacheWrite - c.cacheWriteLong) * r[3] + Double(c.cacheWriteLong) * r[4]
        return (short + writes) / 1_000_000
    }
}
