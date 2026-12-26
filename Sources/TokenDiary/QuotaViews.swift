import SwiftUI
import TokenDiaryCore

struct QuotaSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16, alignment: .top)], alignment: .leading, spacing: 16) {
            card("claude") { claudeSetup }
            card("codex") { codexSetup }
            if model.usesAntigravity || model.quotas.contains(where: { $0.id == "antigravity" }) { card("antigravity") { antigravitySetup } }
            ForEach(model.quotas.filter { $0.id.hasPrefix("custom:") }) { QuotaCard(snapshot: $0) }
        }
    }

    @ViewBuilder private func card(_ id: String, @ViewBuilder empty: () -> some View) -> some View {
        if let snapshot = model.quotas.first(where: { $0.id == id }) {
            QuotaCard(snapshot: snapshot, error: id == "codex" ? model.codexError : id == "antigravity" ? model.antigravityError : nil)
        } else {
            VStack(alignment: .leading, spacing: 10) { empty() }
                .font(.callout)
                .cardStyle()
        }
    }

    @ViewBuilder private var claudeSetup: some View {
        Text("Claude Code").fontWeight(.medium)
        switch model.bridge {
        case .connected:
            Text("已接入。在终端里用一次 Claude Code，额度就会出现。").foregroundStyle(.secondary)
        case .notConnected, .movedAway:
            Text(model.bridge == .movedAway ? "之前的接入指向旧应用，需要重新接入。用量统计不受影响。" : "接入后可以看到 5 小时和 7 天的剩余额度。用量统计不需要接入。")
                .foregroundStyle(.secondary)
            Button(model.bridge == .movedAway ? "重新接入" : "接入 Claude Code") { model.connectClaude() }
                .buttonStyle(.glass)
        }
    }

    @ViewBuilder private var antigravitySetup: some View {
        Text("Antigravity").fontWeight(.medium)
        Text(model.antigravityError ?? "打开 Antigravity 或 agy 后，几分钟内会显示额度。用量统计不受影响。").foregroundStyle(.secondary)
    }

    @ViewBuilder private var codexSetup: some View {
        Text("Codex").fontWeight(.medium)
        Text(model.codexError ?? "正在读取额度…").foregroundStyle(.secondary)
        if model.codexError != nil {
            Button("选择 Codex 程序…") { model.chooseCodex() }.buttonStyle(.glass)
        }
    }
}

struct QuotaCard: View {
    @Environment(AppModel.self) private var model
    var snapshot: QuotaSnapshot
    var error: String?

    var body: some View {
        let samples = trend
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(snapshot.name).fontWeight(.medium)
                if let plan = snapshot.planType { Text(plan.capitalized).foregroundStyle(.secondary) }
                Spacer()
                if error != nil || snapshot.stale(at: model.now) {
                    Label("更新于 \(snapshot.observedAt.formatted(.relative(presentation: .named).locale(Locale(identifier: "zh_CN"))))", systemImage: "clock")
                        .font(.caption).foregroundStyle(.secondary)
                        .help(error ?? "这不是最新额度，再次使用后会更新")
                }
            }
            ForEach(snapshot.windows) { QuotaRow(window: $0, now: model.now) }
            if samples.count > 1 { QuotaTrend(samples: samples, color: UsageSource(rawValue: snapshot.id)?.color ?? .accentColor) }
        }
        .cardStyle()
    }

    /// 走势只画最长的那个窗口，短窗口几小时就重置一次，看不出趋势。
    private var trend: [QuotaSample] {
        guard let window = snapshot.windows.last else { return [] }
        return model.quotaHistory.filter { $0.provider == snapshot.id && $0.window == window.id }
    }
}

struct QuotaRow: View {
    var window: QuotaWindow
    var now: Date

    var body: some View {
        let expired = window.expired(at: now), low = !expired && window.remaining <= 20
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label)
                if low { Label("快用完了", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red) }
                Spacer()
                Text(expired ? "—" : "剩 \(Int(window.remaining))%").monospacedDigit().fontWeight(.medium)
            }
            Bar(fraction: expired ? 0 : window.remaining / 100, color: low ? .red : .accentColor)
            if let reset = window.resetsAt {
                Text(Display.untilReset(reset, now: now)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// 内容层用系统填充色，玻璃只留给浮在内容上方的控件。
    func cardStyle() -> some View {
        frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(16)
            .background(.background.secondary, in: .rect(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.separator.opacity(0.5)) }
    }
}
