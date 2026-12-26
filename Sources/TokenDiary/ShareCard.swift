import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import TokenDiaryCore
import UniformTypeIdentifiers

enum CardTheme: String, CaseIterable, Identifiable {
    case light, dark, blue, orange
    var id: String { rawValue }
    var name: String {
        switch self {
        case .light: "浅色"
        case .dark: "深色"
        case .blue: "蓝色"
        case .orange: "橙色"
        }
    }
    var background: Color {
        switch self {
        case .light: Color(white: 0.97)
        case .dark: Color(white: 0.09)
        case .blue: Color(red: 0.0, green: 0.36, blue: 0.87)
        case .orange: Color(red: 0.80, green: 0.32, blue: 0.02)
        }
    }
    var ink: Color { self == .light ? Color(white: 0.08) : .white }
    var panel: Color {
        switch self {
        case .light: .white
        case .dark: Color(white: 0.15)
        case .blue, .orange: .white.opacity(0.14)
        }
    }
    var tint: Color {
        switch self {
        case .light: Color(red: 0, green: 0.48, blue: 1)
        case .dark: Color(red: 0.25, green: 0.62, blue: 1)
        case .blue, .orange: .white
        }
    }
}

/// 固定 540×720 的卡片，按 2 倍导出成 1080×1440（3:4）。账号和邮箱永远不会出现在上面。
struct ShareCard: View {
    static let size = CGSize(width: 540, height: 720)
    var report: Report
    var activity: Activity
    var countsCacheReads: Bool
    var theme: CardTheme
    var nickname: String
    var showsCost: Bool
    var showsProjects: Bool

    private func total(_ counts: TokenCounts) -> Int { counts.total(includingCacheReads: countsCacheReads) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(nickname.isEmpty ? "我的 AI 用量" : "\(nickname) 的 AI 用量").font(.system(size: 22, weight: .semibold)).lineLimit(1)
                Spacer()
                Text(report.range == .all ? "累计" : report.range.name).font(.system(size: 17)).opacity(0.65)
            }
            number.padding(.top, 14)
            if let habit = report.habit {
                HStack(spacing: 10) {
                    Text(habit.title).font(.system(size: 17, weight: .semibold))
                        .padding(.horizontal, 13).padding(.vertical, 6)
                        .background(theme.panel, in: .capsule)
                    Text(habit.detail).font(.system(size: 15)).opacity(0.75)
                }
                .padding(.top, 10)
            }
            Spacer(minLength: 14)
            heatmap
            Spacer(minLength: 14)
            HStack(alignment: .top, spacing: 12) {
                ranking("常用模型", report.models)
                if showsProjects { ranking("主要项目", report.projects) } else { facts }
            }
            Spacer(minLength: 14)
            footer
        }
        .padding(32)
        .frame(width: Self.size.width, height: Self.size.height)
        .foregroundStyle(theme.ink)
        .background(theme.background)
        .environment(\.colorScheme, theme == .light ? .light : .dark)
    }

    private var number: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(Display.tokens(total(report.total))).font(.system(size: 76, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
                Text("token").font(.system(size: 22, weight: .medium)).opacity(0.65)
            }
            HStack(spacing: 14) {
                if showsCost, report.total.cost > 0 { Text("按 API 价约 \(Display.dollars(report.total.cost))") }
                Text("\(report.sessions) 个会话")
                Text("\(report.total.messages.formatted()) 次回复")
            }
            .font(.system(size: 17)).opacity(0.75)
        }
    }

    private var heatmap: some View {
        let grid = HeatmapGrid(values: activity.days.mapValues(total), weeks: 26)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("近半年").fontWeight(.semibold)
                Spacer()
                Text("连续 \(activity.currentStreak) 天 · 最长 \(activity.longestStreak) 天").opacity(0.75)
            }
            .font(.system(size: 15))
            HStack(alignment: .top, spacing: 3) {
                ForEach(grid.weeks.indices, id: \.self) { week in
                    VStack(spacing: 3) {
                        ForEach(grid.weeks[week]) { day in
                            RoundedRectangle(cornerRadius: 3.5)
                                .fill(HeatmapGrid.color(day.level, tint: theme.tint, empty: theme.ink.opacity(0.08)))
                                .aspectRatio(1, contentMode: .fit)
                        }
                        if grid.weeks[week].count < 7 { // 本周还没到的日子留空，格子大小保持一致
                            ForEach(grid.weeks[week].count..<7, id: \.self) { _ in Color.clear.aspectRatio(1, contentMode: .fit) }
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(theme.panel, in: .rect(cornerRadius: 20))
    }

    private func ranking(_ title: String, _ items: [Report.Item]) -> some View {
        let ranked = items.map { ($0, total($0.counts)) }.sorted { $0.1 > $1.1 }
        let sum = Double(max(ranked.reduce(0) { $0 + $1.1 }, 1))
        return panel(title) {
            ForEach(ranked.prefix(3), id: \.0.id) { item, value in
                VStack(spacing: 5) {
                    HStack {
                        Text(item.name).lineLimit(1)
                        Spacer(minLength: 4)
                        Text((Double(value) / sum).formatted(.percent.precision(.fractionLength(0)))).monospacedDigit().opacity(0.75)
                    }
                    Capsule().fill(theme.ink.opacity(0.1)).frame(height: 5).overlay(alignment: .leading) {
                        GeometryReader { Capsule().fill(theme.tint).frame(width: max(5, $0.size.width * Double(value) / sum)) }
                    }
                }
            }
        }
    }

    private var facts: some View {
        let peak = activity.peak(in: report.domain, by: total)
        return panel("数字") {
            fact("模型写了", Display.tokens(report.total.output))
            fact("缓存命中", report.total.cacheHitRate.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—")
            if let peak { fact("最猛的一天", peak.date.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))) }
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack { Text(label).opacity(0.75); Spacer(minLength: 4); Text(value).fontWeight(.semibold).monospacedDigit() }.frame(height: 24)
    }

    private func panel(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(title).fontWeight(.semibold)
            content()
            Spacer(minLength: 0)
        }
        .font(.system(size: 15))
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 168, maxHeight: 168, alignment: .topLeading)
        .background(theme.panel, in: .rect(cornerRadius: 20))
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let icon = NSImage(named: "AppIcon") { Image(nsImage: icon).resizable().frame(width: 46, height: 46) }
            VStack(alignment: .leading, spacing: 2) {
                Text("Token 日记").font(.system(size: 17, weight: .semibold))
                Text("扫码看看你用了多少").font(.system(size: 14)).opacity(0.7)
            }
            Spacer()
            if let code = Self.qrCode {
                Image(nsImage: code).interpolation(.none).resizable().frame(width: 58, height: 58)
                    .padding(6).background(.white, in: .rect(cornerRadius: 10))
            }
        }
    }

    private static let qrCode: NSImage? = {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(AppModel.website.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }()

    @MainActor func png() -> Data? {
        let renderer = ImageRenderer(content: self)
        renderer.scale = 2
        return renderer.cgImage.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
}

struct ShareSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("cardTheme") private var theme = CardTheme.light
    @AppStorage("cardNickname") private var nickname = ""
    @AppStorage("cardShowsCost") private var showsCost = true
    @AppStorage("cardShowsProjects") private var showsProjects = false
    @State private var copied = false

    private var card: ShareCard {
        ShareCard(report: model.report ?? Report(), activity: model.activity, countsCacheReads: model.countsCacheReads,
                  theme: theme, nickname: nickname, showsCost: showsCost, showsProjects: showsProjects)
    }

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            card
                .clipShape(.rect(cornerRadius: 28))
                .scaleEffect(0.75)
                .frame(width: ShareCard.size.width * 0.75, height: ShareCard.size.height * 0.75)
                .shadow(color: .black.opacity(0.18), radius: 18, y: 6)
                .padding(28)
            VStack(spacing: 0) {
                Form {
                    Picker("时间", selection: $model.range) { ForEach(ReportRange.allCases) { Text($0.name).tag($0) } }
                    Picker("颜色", selection: $theme) { ForEach(CardTheme.allCases) { Text($0.name).tag($0) } }
                    TextField("昵称", text: $nickname, prompt: Text("可不填"))
                    Section {
                        Toggle("显示金额", isOn: $showsCost)
                        Toggle("显示项目名", isOn: $showsProjects)
                    } footer: {
                        Text("图片在这台 Mac 上生成，不会上传，也不含账号信息。")
                    }
                }
                .formStyle(.grouped)
                GlassEffectContainer {
                    VStack(spacing: 10) {
                        Button { copy() } label: { Label(copied ? "已复制" : "复制图片", systemImage: copied ? "checkmark" : "doc.on.doc").frame(maxWidth: .infinity) }
                            .buttonStyle(.glassProminent).keyboardShortcut("c", modifiers: [.command, .shift])
                        HStack(spacing: 10) {
                            Button { save() } label: { Text("存储…").frame(maxWidth: .infinity) }.keyboardShortcut("s")
                            ShareButton { card.png() }
                        }
                        .buttonStyle(.glass)
                        Button("完成") { dismiss() }.buttonStyle(.glass).keyboardShortcut(.cancelAction)
                    }
                    .controlSize(.large)
                }
                .padding(20)
            }
            .frame(width: 290)
        }
        .frame(height: ShareCard.size.height * 0.75 + 56)
        .onChange(of: "\(theme)\(nickname)\(showsCost)\(showsProjects)\(model.range)") { copied = false }
    }

    private func copy() {
        guard let data = card.png() else { return }
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setData(data, forType: .png)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "我的 AI 用量.png"
        guard panel.runModal() == .OK, let url = panel.url, let data = card.png() else { return }
        do { try data.write(to: url) } catch { model.alert = "存储失败：\(error.localizedDescription)" }
    }
}

/// 点了才生成图片，再弹出系统共享菜单。
private struct ShareButton: View {
    var data: () -> Data?
    @State private var anchor = NSView()

    var body: some View {
        Button {
            guard let data = data() else { return }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("我的 AI 用量.png")
            guard (try? data.write(to: url)) != nil else { return }
            NSSharingServicePicker(items: [url]).show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        } label: { Text("共享…").frame(maxWidth: .infinity) }
        .background(Anchor(view: anchor))
    }

    private struct Anchor: NSViewRepresentable {
        var view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ nsView: NSView, context: Context) {}
    }
}
