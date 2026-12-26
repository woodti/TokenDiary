import SwiftUI
import TokenDiaryCore

struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(Page.allCases, selection: $model.page) { page in
                Label(page.name, systemImage: page.symbol).tag(page)
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 170, max: 220)
        } detail: {
            detail
                .navigationTitle((model.page ?? .overview).name)
                .navigationSubtitle(model.isDemo ? "演示数据" : "")
                .toolbar { toolbar }
        }
        .onAppear { NSApp.setActivationPolicy(.regular) }
        .sheet(isPresented: $model.isSharing) { ShareSheet() }
        .alert("Token 日记", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("好") {}
        } message: { Text(model.alert ?? "") }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        @Bindable var model = model
        if model.page != .quota {
            ToolbarItem(placement: .principal) {
                Picker("时间范围", selection: $model.range) {
                    ForEach(ReportRange.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            ToolbarItem { FilterMenu() }
        }
        ToolbarItem {
            Button("刷新", systemImage: "arrow.clockwise") { Task { await model.refresh(quota: true) } }
                .symbolEffect(.rotate, isActive: model.isRefreshing)
                .help("刷新（⌘R）")
        }
        ToolbarSpacer(.fixed)
        ToolbarItem(placement: .primaryAction) {
            Button("分享卡片", systemImage: "square.and.arrow.up") { model.isSharing = true }
                .buttonStyle(.glassProminent)
                .disabled(model.report?.isEmpty != false)
                .help("把用量做成一张图（⇧⌘S）")
        }
    }

    @ViewBuilder private var detail: some View {
        if let report = model.report {
            VStack(spacing: 0) {
                if model.filter.isActive, model.page != .quota { FilterBar() }
                switch model.page ?? .overview {
                case .quota: ScrollView { QuotaSection().padding(24) }
                case _ where report.isEmpty: EmptyUsage()
                case .overview: Overview(report: report)
                case .models: BreakdownPage(report: report, items: report.models, column: "模型") { model.filter.model = $0 }
                case .projects: BreakdownPage(report: report, items: report.projects, column: "项目") { model.filter.project = $0 }
                case .accounts: BreakdownPage(report: report, items: named(report.accounts), column: "账号", renames: true) { model.filter.account = $0 }
                }
            }
        } else {
            ProgressView("正在读取本机日志…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func named(_ items: [Report.Item]) -> [Report.Item] {
        items.map { var item = $0; item.name = model.accountName(item.id); return item }
    }
}

private struct EmptyUsage: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ContentUnavailableView {
            Label("这段时间没有用量", systemImage: "chart.bar")
        } description: {
            Text("用过 Claude Code、Codex、Antigravity 或 OpenCode 后，这里会自动出现统计。")
        } actions: {
            if model.filter.isActive { Button("清除筛选") { model.filter = UsageFilter() } }
            else if model.range != .all { Button("看全部时间") { model.range = .all } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FilterMenu: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Menu("筛选", systemImage: model.filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease") {
            Picker("来源", selection: $model.filter.source) {
                Text("全部").tag(UsageSource?.none)
                ForEach(UsageSource.allCases) { Text($0.name).tag(Optional($0)) }
            }
            Picker("账号", selection: $model.filter.account) {
                Text("全部").tag(String?.none)
                ForEach(model.accounts) { Text($0.label).tag(Optional($0.id)) }
            }
            Picker("模型", selection: $model.filter.model) {
                Text("全部").tag(String?.none)
                ForEach(model.modelRanking, id: \.self) { Text(Display.model($0)).tag(Optional($0)) }
            }
            Divider()
            Button("清除筛选") { model.filter = UsageFilter() }.disabled(!model.filter.isActive)
        }
        .pickerStyle(.menu)
        .help("按来源、账号或模型筛选")
    }
}

/// 正在生效的筛选，点一下去掉。
private struct FilterBar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        GlassEffectContainer {
            HStack(spacing: 8) {
                if let value = model.filter.source { chip(value.name) { model.filter.source = nil } }
                if let value = model.filter.account { chip(model.accountName(value)) { model.filter.account = nil } }
                if let value = model.filter.model { chip(Display.model(value)) { model.filter.model = nil } }
                if let value = model.filter.project { chip(value.isEmpty ? "未知项目" : (value as NSString).lastPathComponent) { model.filter.project = nil } }
                Spacer()
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 8)
    }
    private func chip(_ text: String, remove: @escaping () -> Void) -> some View {
        Button(action: remove) { Label(text, systemImage: "xmark").labelStyle(.titleAndIcon).lineLimit(1) }
            .buttonStyle(.glass).controlSize(.small).help("去掉这个筛选")
    }
}

// MARK: 概览

private struct Overview: View {
    @Environment(AppModel.self) private var model
    var report: Report

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Hero(report: report)
                UsageChart(report: report).cardStyle()
                HeatmapView().cardStyle()
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) { rankings }.frame(minWidth: 620)
                    VStack(spacing: 16) { rankings }
                }
            }
            .padding(24)
            .frame(maxWidth: 1_080)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var rankings: some View {
        Ranking(title: "常用模型", items: report.models, color: { model.modelGroup($0.id).color }, more: { model.page = .models })
        Ranking(title: "主要项目", items: report.projects, color: { _ in .accentColor }, more: { model.page = .projects })
    }
}

/// 一个主数字，加上它由什么组成。
private struct Hero: View {
    @Environment(AppModel.self) private var model
    var report: Report

    var body: some View {
        let total = report.total
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .bottom, spacing: 40) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.countsCacheReads ? "总用量" : "总用量（不含缓存读取）").font(.callout).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(Display.tokens(model.total(total)))
                            .font(.system(size: 52, weight: .semibold, design: .rounded))
                            .contentTransition(.numericText())
                            .help("\(model.total(total).formatted()) token")
                        change
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("按 API 价约").font(.callout).foregroundStyle(.secondary)
                    Text(Display.dollars(total.cost))
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .contentTransition(.numericText())
                }
                .padding(.bottom, 8)
                .help(total.unpriced > 0 ? "有 \(Display.tokens(total.unpriced)) token 的模型没有公开价格，没算进来" : "按官方 API 标准价折算，不是订阅的实际花费")
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            HStack(spacing: 0) {
                stat("输入", Display.tokens(total.input), "没有命中缓存的新内容")
                stat("输出", Display.tokens(total.output), "模型写出来的内容，包含推理")
                stat("缓存读取", Display.tokens(total.cacheRead), "重复发送的上下文，单价远低于输入")
                stat("缓存命中", total.cacheHitRate.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—", "输入侧来自缓存的比例")
                stat("会话", report.sessions.formatted(), "用过的对话数")
                stat("回复", total.messages.formatted(), "模型回复的次数")
            }
        }
        .padding(.horizontal, 4)
        .animation(.snappy, value: report)
    }

    @ViewBuilder private var change: some View {
        if let previous = report.previous, model.total(previous) > 0 {
            let ratio = Double(model.total(report.total)) / Double(model.total(previous)) - 1
            Label((abs(ratio) >= 9.995 ? "超过 10 倍" : abs(ratio).formatted(.percent.precision(.fractionLength(0)))), systemImage: ratio >= 0 ? "arrow.up.right" : "arrow.down.right")
                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                .help(report.range == .today ? "和昨天同一时间相比" : "和\(report.range == .week ? "前 7 天" : "前 30 天")同期相比")
        }
    }

    private func stat(_ label: String, _ value: String, _ help: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(help)
    }
}

private struct Ranking: View {
    @Environment(AppModel.self) private var model
    var title: String
    var items: [Report.Item]
    var color: (Report.Item) -> Color
    var more: () -> Void

    var body: some View {
        let ranked = items.map { ($0, model.total($0.counts)) }.sorted { $0.1 > $1.1 }
        let top = max(ranked.first?.1 ?? 0, 1), sum = max(ranked.reduce(0) { $0 + $1.1 }, 1)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button("全部 \(items.count) 个", action: more).buttonStyle(.link).font(.callout)
            }
            ForEach(ranked.prefix(5), id: \.0.id) { item, value in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(Display.tokens(value)).monospacedDigit()
                        Text((Double(value) / Double(sum)).formatted(.percent.precision(.fractionLength(0))))
                            .foregroundStyle(.secondary).monospacedDigit().frame(width: 38, alignment: .trailing)
                    }
                    Bar(fraction: Double(value) / Double(top), color: color(item))
                }
                .help(item.id)
                .accessibilityElement(children: .combine)
            }
        }
        .cardStyle()
    }
}

struct Bar: View {
    var fraction: Double
    var color: Color
    var body: some View {
        Capsule().fill(.primary.opacity(0.08)).frame(height: 6).overlay(alignment: .leading) {
            GeometryReader { proxy in
                Capsule().fill(color).frame(width: fraction > 0 ? max(6, proxy.size.width * min(1, fraction)) : 0)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: 明细表

private struct BreakdownPage: View {
    @Environment(AppModel.self) private var model
    @State private var order = [KeyPathComparator(\Row.total, order: .reverse)]
    @State private var selection: String?
    @State private var renaming: String?
    @State private var newName = ""
    var report: Report
    var items: [Report.Item]
    var column: String
    var renames = false
    var drill: (String) -> Void

    struct Row: Identifiable {
        var item: Report.Item
        var total: Int
        var share: Double
        var id: String { item.id }
        var name: String { item.name }
        var output: Int { item.counts.output }
        var input: Int { item.counts.input }
        var cache: Int { item.counts.cacheRead }
        var cost: Double { item.counts.cost }
        var sessions: Int { item.sessions }
    }

    var body: some View {
        let sum = max(model.total(report.total), 1)
        let rows = items.map { item in
            let total = model.total(item.counts)
            return Row(item: item, total: total, share: Double(total) / Double(sum))
        }.sorted(using: order)
        VStack(spacing: 0) {
            UsageChart(report: report, height: 150, fixed: renames ? .account : .model).padding(.horizontal, 24).padding(.vertical, 16)
            Divider()
            Table(rows, selection: $selection, sortOrder: $order) {
                TableColumn(column, value: \.name) { row in
                    HStack(spacing: 8) {
                        if column == "模型" { Circle().fill(model.modelGroup(row.id).color).frame(width: 8, height: 8) }
                        else if let source = row.item.source { Image(systemName: source.symbol).foregroundStyle(source.color).help(source.name) }
                        Text(row.name).lineLimit(1).truncationMode(.middle).help(row.id)
                    }
                }
                .width(min: 130, ideal: 190)
                TableColumn("总用量", value: \.total) { number(Display.tokens($0.total)) }.width(min: 70, ideal: 84).alignment(.trailing)
                TableColumn("占比", value: \.share) { row in
                    HStack(spacing: 8) {
                        Bar(fraction: row.share, color: .accentColor).frame(minWidth: 30)
                        Text(row.share.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit().fixedSize().frame(width: 42, alignment: .trailing)
                    }
                }
                .width(min: 80, ideal: 120)
                TableColumn("输入", value: \.input) { number(Display.tokens($0.input)) }.width(min: 62, ideal: 74).alignment(.trailing)
                TableColumn("输出", value: \.output) { number(Display.tokens($0.output)) }.width(min: 62, ideal: 74).alignment(.trailing)
                TableColumn("缓存读取", value: \.cache) { number(Display.tokens($0.cache)) }.width(min: 70, ideal: 80).alignment(.trailing)
                TableColumn("会话", value: \.sessions) { number($0.sessions.formatted()) }.width(min: 40, ideal: 50).alignment(.trailing)
                TableColumn("API 价约", value: \.cost) { row in
                    number(row.item.counts.unpriced > 0 && row.cost == 0 ? "无价格" : Display.dollars(row.cost))
                }
                .width(min: 66, ideal: 78).alignment(.trailing)
            }
            .alternatingRowBackgrounds(.disabled)
            .contextMenu(forSelectionType: String.self) { ids in
                if let id = ids.first {
                    Button("只看这个\(column)") { drill(id); model.page = .overview }
                    if renames, !id.isEmpty { Button("重命名…") { newName = model.accountName(id); renaming = id } }
                    if column == "项目", FileManager.default.fileExists(atPath: id) {
                        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: id)]) }
                    }
                }
            } primaryAction: { ids in
                if let id = ids.first { drill(id); model.page = .overview }
            }
        }
        .alert("重命名账号", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("名称", text: $newName)
            Button("好") { if let renaming { model.rename(account: renaming, to: newName) } }
            Button("取消", role: .cancel) {}
        } message: { Text("只影响这台 Mac 上的显示。留空会恢复原名。") }
    }

    private func number(_ text: String) -> some View {
        Text(text).monospacedDigit()
    }
}
