import Charts
import SwiftUI
import TokenDiaryCore

private let chinese = Locale(identifier: "zh_CN")

enum ChartGrouping: String, CaseIterable, Identifiable {
    case model, source, account
    var id: String { rawValue }
    var name: String {
        switch self {
        case .model: "按模型"
        case .source: "按来源"
        case .account: "按账号"
        }
    }
}

struct StackedPoint: Identifiable {
    var date: Date
    var name: String
    var color: Color
    var order: Int
    var value: Int
    var id: String { "\(date.timeIntervalSince1970)-\(name)" }

    @MainActor static func make(_ report: Report, by grouping: ChartGrouping, model: AppModel) -> [StackedPoint] {
        struct Key: Hashable { var date: Date, name: String }
        var result: [Key: StackedPoint] = [:]
        for point in report.points {
            let group = switch grouping {
            case .source: (name: point.source.name, color: point.source.color, order: UsageSource.allCases.firstIndex(of: point.source) ?? 0)
            case .model: model.modelGroup(point.model)
            case .account: model.accountGroup(point.account)
            }
            result[Key(date: point.date, name: group.name), default: StackedPoint(date: point.date, name: group.name, color: group.color, order: group.order, value: 0)]
                .value += model.total(point.counts)
        }
        return result.values.sorted { ($0.date, $0.order) < ($1.date, $1.order) }
    }
}

struct UsageChart: View {
    @Environment(AppModel.self) private var model
    @State private var hovered: Date?
    @AppStorage("chartGrouping") private var grouping = ChartGrouping.model
    var report: Report
    var height: CGFloat = 230
    /// 页面本身就是某个维度时固定分组，不再给选择。
    var fixed: ChartGrouping?

    var body: some View {
        let points = StackedPoint.make(report, by: fixed ?? grouping, model: model)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("用量趋势").font(.headline)
                Spacer()
                if fixed == nil {
                    Picker("分组", selection: $grouping) { ForEach(ChartGrouping.allCases) { Text($0.name).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
                }
            }
            chart(points)
            ChartLegend(entries: legend(points))
        }
    }

    private func legend(_ points: [StackedPoint]) -> [ChartLegend.Entry] {
        let groups: [[StackedPoint]] = Dictionary(grouping: points, by: \.name).values.sorted { $0[0].order < $1[0].order }
        return groups.map { group in
            let total: Int = group.reduce(0) { $0 + $1.value }
            return ChartLegend.Entry(name: group[0].name, color: group[0].color, value: Display.tokens(total))
        }
    }

    private func chart(_ points: [StackedPoint]) -> some View {
        let bucket = hovered.flatMap { date in Calendar.current.dateInterval(of: report.unit, for: date)?.start }
            .flatMap { start in points.contains { $0.date == start } ? start : nil }
        return Chart {
            ForEach(points) { point in
                BarMark(x: .value("时间", point.date, unit: report.unit), y: .value("用量", point.value), width: .ratio(0.72))
                    .foregroundStyle(point.color)
                    .cornerRadius(3)
                    .opacity(bucket == nil || bucket == point.date ? 1 : 0.35)
                    .accessibilityLabel("\(title(point.date)) \(point.name)")
                    .accessibilityValue(Display.tokens(point.value))
            }
            if let bucket {
                RuleMark(x: .value("时间", bucket, unit: report.unit))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        tooltip(bucket, points.filter { $0.date == bucket })
                    }
            }
        }
        .chartXScale(domain: report.domain)
        .chartXSelection(value: $hovered)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(.quaternary)
                AxisValueLabel { if let number = value.as(Double.self) { Text(Display.tokens(Int(number))) } }
            }
        }
        .chartXAxis {
            AxisMarks(values: labelDates) { value in
                AxisValueLabel(anchor: .top) { if let date = value.as(Date.self) { Text(axisLabel(date)).fixedSize() } }
            }
        }
        .frame(height: height)
    }

    /// 标签落在柱子正中：每隔几根取一根，时间取这一段的中点。
    private var labelDates: [Date] {
        let calendar = Calendar.current
        var starts: [Date] = [], date = report.domain.lowerBound
        while date < report.domain.upperBound, let next = calendar.date(byAdding: report.unit, value: 1, to: date) {
            starts.append(date.addingTimeInterval(next.timeIntervalSince(date) / 2))
            date = next
        }
        let step = max(1, Int((Double(starts.count) / 8).rounded(.up)))
        return stride(from: 0, to: starts.count, by: step).map { starts[$0] }
    }

    private func tooltip(_ date: Date, _ points: [StackedPoint]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title(date)).foregroundStyle(.secondary)
                Spacer(minLength: 16)
                Text(Display.tokens(points.reduce(0) { $0 + $1.value })).fontWeight(.semibold)
            }
            ForEach(points.sorted { $0.value > $1.value }) { point in
                HStack(spacing: 6) {
                    Circle().fill(point.color).frame(width: 7, height: 7)
                    Text(point.name)
                    Spacer(minLength: 16)
                    Text(Display.tokens(point.value)).monospacedDigit()
                }
            }
        }
        .font(.caption)
        .fixedSize()
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.separator) }
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
    }

    private func title(_ date: Date) -> String {
        switch report.unit {
        case .hour: "\(Calendar.current.component(.hour, from: date)) 点"
        case .month: date.formatted(.dateTime.year().month().locale(chinese))
        default: date.formatted(.dateTime.month().day().weekday().locale(chinese))
        }
    }
    private func axisLabel(_ date: Date) -> String {
        switch report.unit {
        case .hour: "\(Calendar.current.component(.hour, from: date)):00"
        case .month: date.formatted(.dateTime.month().locale(chinese))
        default: "\(Calendar.current.component(.month, from: date))/\(Calendar.current.component(.day, from: date))"
        }
    }
}

struct ChartLegend: View {
    struct Entry: Identifiable { var name: String, color: Color, value: String; var id: String { name } }
    var entries: [Entry]
    var body: some View {
        // 名字长的时候横向滚动，不撑宽窗口。
        ScrollView(.horizontal) {
            HStack(spacing: 18) {
                ForEach(entries) { entry in
                    HStack(spacing: 6) {
                        Circle().fill(entry.color).frame(width: 8, height: 8)
                        Text(entry.name).foregroundStyle(.secondary)
                        Text(entry.value).monospacedDigit()
                    }
                    .fixedSize()
                }
            }
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .font(.caption)
    }
}

/// 热力图的数据：按周排成列，周一在最上。应用里和分享卡片共用。
struct HeatmapGrid {
    struct Day: Identifiable { var date: Date, value: Int, level: Int; var id: Date { date } }
    var weeks: [[Day]] = []
    var months: [(column: Int, name: String)] = []

    init(values: [Date: Int], weeks count: Int, now: Date = Date()) {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        let today = calendar.startOfDay(for: now)
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: today)?.start,
              let start = calendar.date(byAdding: .weekOfYear, value: 1 - count, to: thisWeek) else { return }
        // 按四分位分档，偶尔一天特别多也不会让其他天都变成最浅。
        let sorted = values.filter { $0.key >= start && $0.value > 0 }.values.sorted()
        func level(_ value: Int) -> Int {
            guard value > 0, !sorted.isEmpty else { return 0 }
            return 1 + [0.25, 0.5, 0.75].filter { value > sorted[Int(Double(sorted.count - 1) * $0)] }.count
        }
        for week in 0..<count {
            let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: week * 7 + $0, to: start) }.filter { $0 <= today }
            weeks.append(days.map { Day(date: $0, value: values[$0] ?? 0, level: level(values[$0] ?? 0)) })
            if let first = days.first(where: { calendar.component(.day, from: $0) == 1 }) {
                months.append((week, "\(calendar.component(.month, from: first))月"))
            }
        }
    }

    static func color(_ level: Int, tint: Color, empty: Color) -> Color {
        level == 0 ? empty : tint.opacity([0.28, 0.5, 0.75, 1][level - 1])
    }
}

struct HeatmapView: View {
    @Environment(AppModel.self) private var model
    @State private var width: CGFloat = 600
    @State private var hovered: HeatmapGrid.Day?
    private let gap: CGFloat = 3

    var body: some View {
        // 至少显示半年；用得更久就多显示几周，最多一年。格子跟着宽度放大，不留半边空白。
        let used = model.activity.days.keys.min().map { Int(model.now.timeIntervalSince($0) / (7 * 86_400)) + 2 } ?? 0
        let weeks = min(53, max(26, used), max(8, Int((width + gap) / (10 + gap))))
        let cell = min(20, max(8, ((width + gap) / CGFloat(weeks) - gap).rounded(.down)))
        let grid = HeatmapGrid(values: model.activity.days.mapValues { model.total($0) }, weeks: weeks, now: model.now)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("每日活跃").font(.headline)
                Spacer()
                if let hovered {
                    Text("\(hovered.date.formatted(.dateTime.month().day().weekday().locale(chinese)))　\(hovered.value > 0 ? Display.tokens(hovered.value) : "没有使用")")
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            HStack(alignment: .top, spacing: 28) {
                cells(grid, cell: cell)
                    // minWidth 为 0 才能随窗口变窄，否则格子会把整列撑住。
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                facts
            }
        }
    }

    private var facts: some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 14) {
            GridRow { fact("当前连续", "\(model.activity.currentStreak) 天"); fact("最长连续", "\(model.activity.longestStreak) 天") }
            GridRow {
                fact("用过的天数", "\(model.activity.days.count) 天")
                fact("最多的一天", model.activity.peak { model.total($0) }.map { $0.date.formatted(.dateTime.month().day().locale(chinese)) } ?? "—")
            }
        }
        .fixedSize()
        .padding(.top, 17)
    }

    private func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.medium)).monospacedDigit()
        }
    }

    private func cells(_ grid: HeatmapGrid, cell: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topLeading) {
                Color.clear.frame(height: 12)
                ForEach(grid.months, id: \.column) { month in
                    Text(month.name).fixedSize().offset(x: CGFloat(month.column) * (cell + gap))
                }
            }
            .font(.system(size: 10)).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: gap) {
                ForEach(grid.weeks.indices, id: \.self) { week in
                    VStack(spacing: gap) {
                        ForEach(grid.weeks[week]) { day in
                            RoundedRectangle(cornerRadius: cell * 0.24)
                                .fill(HeatmapGrid.color(day.level, tint: .accentColor, empty: .primary.opacity(0.07)))
                                .frame(width: cell, height: cell)
                                .onHover { hovered = $0 ? day : (hovered?.id == day.id ? nil : hovered) }
                        }
                    }
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("每日活跃热力图，连续使用 \(model.activity.currentStreak) 天")
    }
}

/// 近 7 天剩余额度走势，只在有历史时出现。
struct QuotaTrend: View {
    var samples: [QuotaSample]
    var color: Color

    var body: some View {
        Chart(samples) { sample in
            LineMark(x: .value("时间", sample.date), y: .value("剩余", sample.remaining))
                .interpolationMethod(.stepEnd)
                .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))
                .foregroundStyle(color)
        }
        .chartYScale(domain: 0...100)
        .chartYAxis {
            AxisMarks(position: .trailing, values: [0, 50, 100]) { value in
                AxisGridLine().foregroundStyle(.quaternary)
                AxisValueLabel { if let number = value.as(Int.self) { Text("\(number)%") } }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { value in
                AxisValueLabel { if let date = value.as(Date.self) { Text("\(Calendar.current.component(.day, from: date)) 日") } }
            }
        }
        .frame(height: 90)
        .accessibilityLabel("近 7 天剩余额度走势")
    }
}
