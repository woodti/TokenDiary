import Charts
import SwiftUI
import TokenDiaryCore

struct MenuPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(AppUpdater.self) private var updater
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let version = updater.pendingVersion {
                HStack {
                    Label("有新版本 \(version)", systemImage: "arrow.down.circle.fill").font(.callout)
                    Spacer()
                    Button("更新…") { open { updater.checkForUpdates() } }.controlSize(.small)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.countsCacheReads ? "今天" : "今天（不含缓存读取）").font(.subheadline).foregroundStyle(.secondary)
                Text(Display.tokens(model.total(model.today.total)))
                    .font(.system(size: 32, weight: .semibold, design: .rounded))
                    .contentTransition(.numericText())
                if model.today.total.cost > 0 {
                    Text("API 价约 \(Display.dollars(model.today.total.cost))").font(.callout).foregroundStyle(.secondary)
                }
                let used = UsageSource.allCases.filter { model.total(model.today.bySource[$0] ?? TokenCounts()) > 0 }
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 4) {
                    ForEach(used) { source in
                        HStack(spacing: 5) {
                            Circle().fill(source.color).frame(width: 7, height: 7)
                            Text(source.name).foregroundStyle(.secondary)
                            Text(Display.tokens(model.total(model.today.bySource[source] ?? TokenCounts()))).monospacedDigit()
                        }
                    }
                }
                .font(.caption)
                .padding(.top, 6)
            }
            Chart(StackedPoint.make(model.week, by: .source, model: model)) { point in
                BarMark(x: .value("日期", point.date, unit: .day), y: .value("用量", point.value), width: .ratio(0.7))
                    .foregroundStyle(point.color)
                    .cornerRadius(3)
            }
            .chartXScale(domain: model.week.domain)
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { value in
                    AxisValueLabel(centered: true) {
                        if let date = value.as(Date.self) { Text(date.formatted(.dateTime.weekday(.narrow).locale(Locale(identifier: "zh_CN")))) }
                    }
                }
            }
            .frame(height: 76)
            .accessibilityLabel("近 7 天用量")

            ForEach(model.quotas) { snapshot in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(snapshot.name).font(.callout.weight(.medium))
                        Spacer()
                        if snapshot.stale(at: model.now) { Text("待更新").font(.caption).foregroundStyle(.secondary) }
                    }
                    ForEach(snapshot.windows) { QuotaRow(window: $0, now: model.now) }
                }
            }

            GlassEffectContainer {
                HStack(spacing: 8) {
                    Button { open { openWindow(id: "main") } } label: { Text("查看详情").frame(maxWidth: .infinity) }
                    Button("刷新", systemImage: "arrow.clockwise") { Task { await model.refresh(quota: true) } }
                        .symbolEffect(.rotate, isActive: model.isRefreshing)
                        .labelStyle(.iconOnly).help("刷新")
                    Button("设置", systemImage: "gearshape") { open { openSettings() } }.labelStyle(.iconOnly).help("设置")
                    Button("退出", systemImage: "power") { NSApp.terminate(nil) }.labelStyle(.iconOnly).help("退出")
                }
                .buttonStyle(.glass)
                .controlSize(.large)
            }
        }
        .padding(16)
        .frame(width: 320)
        .task { await model.refresh() }
    }

    private func open(_ action: () -> Void) {
        dismiss()
        action()
        NSApp.activate()
    }
}
