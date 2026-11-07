import SwiftUI

struct SeriesSpec {
    let key: String
    let name: String
    let color: Color
    var fill = true
    var dashed = false
    /// Rates and maxima: keep per-pixel peaks at long ranges instead of averaging them away.
    var peak = false
    /// Sub-series drawn under a main series use a thinner line.
    var weight: CGFloat = 1.5
    /// Legend name for a tile too narrow for the full one ("성능" for "성능 코어").
    var short: String?
}

/// A related live value shown in a tile header without being plotted.
struct LaneNote: Identifiable {
    var id: String { label }
    let label: String
    let value: String
    /// Widest typical value: the note keeps this width, so the header neither drifts nor rewraps as digits change.
    var template: String?
    /// State color for the value (memory or thermal pressure), never decoration.
    var tint: Color?
}

/// One history chart: title, series, scale and formatting.
struct LaneSpec: Identifiable {
    let id: String
    let title: String
    let series: [SeriesSpec]
    var stacked = false
    var yRange: ClosedRange<Double>?
    var minYMax: Double = 1
    var binary = false
    /// Band fitted around the data instead of starting at zero (temperature).
    var fitted = false
    var axis: Fmt.Axis = .plain
    /// Full-unit formatter for header values.
    var value: (Double) -> String
    /// Page opened when the title is clicked (Overview).
    var destination: Page?
    var notes: [LaneNote] = []
    /// Metric shown as the headline instead of the default (stack total or single value). When it is one of
    /// the series, that series leaves the legend; otherwise it is read from history (e.g. the reported package power).
    var headlineKey: String?
    /// Two directions of one flow (receive/send, read/write): the second series is drawn below a zero line.
    var mirrored = false
    /// Dashed hairlines at meaningful values (a cluster's maximum clock).
    var references: [Double] = []
}

enum TimeRange: Double, CaseIterable, Identifiable {
    case oneMinute = 60, fiveMinutes = 300, fifteenMinutes = 900, thirtyMinutes = 1800, oneHour = 3600
    var id: Double { rawValue }
    var title: String {
        switch self {
        case .oneMinute: return String(localized: "1분")
        case .fiveMinutes: return String(localized: "5분")
        case .fifteenMinutes: return String(localized: "15분")
        case .thirtyMinutes: return String(localized: "30분")
        case .oneHour: return String(localized: "1시간")
        }
    }
}

/// The visible slice of history shared by a group of charts.
struct HistoryFrame {
    let window: Double
    let times: [Double]
    let start: Double
    let end: Double
    let interval: Double

    init(store: MonitorStore, window: Double) {
        let times = store.history.timeSlice(window: window)
        let end = times.last ?? Date().timeIntervalSince1970
        let start = end - window
        let interval = max(0.5, store.snapshot.interval)
        self.window = window
        self.times = times
        self.end = end
        self.start = start
        self.interval = interval
    }

    /// Lines are broken where samples are further apart than this (sleep, App Nap).
    var gapLimit: Double { max(10, 3 * interval) }

    /// "1분", the span the charts show.
    var title: String { TimeRange(rawValue: window)?.title ?? Fmt.duration(window) }
}

/// The rows of text around every tile's plot, in the manner of Task Manager: title and value, then the legend with the
/// plot's top value at its end, the plot, then the time span with the plot's bottom value at its end. Each row is as
/// tall as its tallest font whatever it holds, so the plots of tiles side by side line up.
enum TileText {
    static let rowSpacing: CGFloat = 4
    /// Header to plot, and plot to footer.
    static let plotGap: CGFloat = 5
    static let footerGap: CGFloat = 3
    /// The footer's font, also used for the overview's core numbers in that row.
    static let footerFont = Font.caption2
    static let footerHeight: CGFloat = 13
}

/// A page's history charts as tiles in two columns, all sharing one time window and one hover position. With an odd
/// number of tiles the first, the page's main chart, takes a whole row with a taller plot, so the grid stays complete.
struct HistoryGrid: View {
    @Environment(MonitorStore.self) private var store
    @Environment(AppSettings.self) private var settings
    let tiles: [GridTile]
    @State private var hover = HoverModel()
    @State private var scales = ScaleMemory()

    static let spacing: CGFloat = 24
    static let plotHeight: CGFloat = 112
    static let widePlotHeight: CGFloat = 150
    /// Width of one column of the page column.
    static var cellWidth: CGFloat { ((Space.pageWidth - spacing) / 2).rounded(.down) }

    init(lanes: [LaneSpec]) { tiles = lanes.map { .lane($0) } }
    init(tiles: [GridTile]) { self.tiles = tiles }

    var body: some View {
        let _ = store.tick
        let frame = HistoryFrame(store: store, window: settings.chartWindow)
        let wide = tiles.count % 2 == 1
        let cells = Array(tiles.dropFirst(wide ? 1 : 0))
        VStack(alignment: .leading, spacing: HistoryGrid.spacing) {
            if wide, let first = tiles.first {
                tile(first, frame: frame, plotHeight: HistoryGrid.widePlotHeight, wide: true)
                    .frame(width: Space.pageWidth)
            }
            ForEach(0..<(cells.count + 1) / 2, id: \.self) { row in
                HStack(alignment: .top, spacing: HistoryGrid.spacing) {
                    ForEach(cells[(row * 2)..<min(cells.count, row * 2 + 2)]) { cell in
                        tile(cell, frame: frame, plotHeight: HistoryGrid.plotHeight, wide: false)
                            .frame(width: HistoryGrid.cellWidth)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func tile(_ tile: GridTile, frame: HistoryFrame, plotHeight: CGFloat, wide: Bool) -> some View {
        switch tile {
        case .lane(let lane):
            LaneTile(lane: lane, frame: frame, hover: hover, scales: scales, plotHeight: plotHeight, wide: wide)
        case .custom(_, let make):
            make(plotHeight)
        }
    }
}

enum GridTile: Identifiable {
    case lane(LaneSpec)
    /// A tile its page draws itself (the Overview's per-core bars). It receives the grid's plot height and keeps the
    /// rows of `TileText`, so it lines up with its neighbour.
    case custom(id: String, (CGFloat) -> AnyView)

    var id: String {
        switch self {
        case .lane(let lane): return lane.id
        case .custom(let id, _): return id
        }
    }
}

/// One chart tile: header rows, the framed plot across the tile's whole width, and the footer row.
private struct LaneTile: View {
    @Environment(MonitorStore.self) private var store
    let lane: LaneSpec
    let frame: HistoryFrame
    let hover: HoverModel
    let scales: ScaleMemory
    let plotHeight: CGFloat
    let wide: Bool

    var body: some View {
        // Series with nothing recorded in the window (no helper, no such sensor) are left out rather than shown as "–".
        // An idle clock domain reports 0 MHz; it is drawn as a gap, not as a plunge to zero.
        let idleIsGap = lane.axis == .frequency || lane.axis == .frequencyMHz
        let series = lane.series.filter { store.history.hasValues($0.key, window: frame.window) }.map { spec in
            var values = store.history.values(spec.key, window: frame.window)
            if idleIsGap { values = values.map { $0 > 0 ? $0 : .nan } }
            return ChartSeries(id: spec.key, name: spec.name, color: spec.color, values: values,
                               fill: spec.fill, dashed: spec.dashed, peak: spec.peak, weight: spec.weight, short: spec.short)
        }
        // A headline metric that is not plotted (e.g. reported package power) is read from history too.
        let external: [Double]? = lane.headlineKey.flatMap { key in
            series.contains { $0.id == key } ? nil : store.history.values(key, window: frame.window)
        }
        let scale = series.isEmpty ? nil : scale(series)
        let edges = scale.map { LaneChart.edgeLabels($0, kind: lane.axis, mirrored: lane.mirrored) }
        VStack(alignment: .leading, spacing: 0) {
            TileHeader(lane: lane, series: series, external: external, frame: frame, hover: hover, top: edges?.top, wide: wide)
            Group {
                if let scale {
                    LaneChart(times: frame.times, series: series, start: frame.start, end: frame.end, scale: scale,
                              stacked: lane.stacked, mirrored: lane.mirrored, axisKind: lane.axis, references: lane.references,
                              gapLimit: frame.gapLimit, interval: frame.interval, hover: hover, accessibilityText: lane.value,
                              valueAxis: false)
                } else {
                    // Nothing recorded for this chart (no helper, no such sensor): the same framed plot, empty.
                    EmptyPlot(window: frame.window)
                }
            }
            .frame(height: plotHeight)
            .padding(.top, TileText.plotGap)
            TileFooter(frame: frame, hover: hover, bottom: edges?.bottom)
                .padding(.top, TileText.footerGap)
        }
    }

    private func scale(_ series: [ChartSeries]) -> LaneScale {
        let source = lane.stacked ? stackedValues(series) : series.map(\.values)
        if lane.mirrored {
            let top = LaneScale.make(series: series.map(\.values), yRange: nil, minYMax: lane.minYMax, binary: lane.binary).yMax
            let proposed = LaneScale(yMin: -top, yMax: top)
            let dataMax = series.flatMap(\.values).filter(\.isFinite).max() ?? 0
            return scales.settle("\(lane.id)@\(frame.window)", proposed: proposed, dataMax: dataMax, now: frame.end)
        }
        let proposed = LaneScale.make(series: source, yRange: lane.yRange, minYMax: lane.minYMax, binary: lane.binary,
                                      fitted: lane.fitted, axis: lane.axis)
        guard lane.yRange == nil, !lane.fitted else { return proposed }
        let dataMax = source.flatMap { $0 }.filter(\.isFinite).max() ?? 0
        return scales.settle("\(lane.id)@\(frame.window)", proposed: proposed, dataMax: dataMax, now: frame.end)
    }
}

/// A tile's two header rows. First row: title and value, with the notes at its end; second row, just above the plot:
/// the legend, with the plot's top value at its end. When that does not fit, the legend moves up beside the title and
/// the notes down; then shorter legend names are tried. Every arrangement has the same two rows.
private struct TileHeader: View {
    let lane: LaneSpec
    let series: [ChartSeries]
    /// Values of a `headlineKey` that is not one of the plotted series.
    let external: [Double]?
    let frame: HistoryFrame
    let hover: HoverModel
    /// The value at the plot's top edge.
    let top: String?
    let wide: Bool

    private var valueFont: Font { wide ? .title.weight(.medium) : .title2 }

    var body: some View {
        // The header follows the pointer: values at the hovered sample, "–" where nothing was recorded.
        let cursor = hover.cursor(start: frame.start, end: frame.end)
        let index = cursor != nil ? hoveredIndex(frame.times, cursor: cursor, interval: frame.interval)
                                  : (frame.times.isEmpty ? nil : frame.times.count - 1)
        ViewThatFits(in: .horizontal) {
            rows(index, inline: EmptyView(), trailing: notes, second: legend(index, short: false))
            rows(index, inline: legend(index, short: false), trailing: EmptyView(), second: notes)
            rows(index, inline: EmptyView(), trailing: notes, second: legend(index, short: true))
            rows(index, inline: legend(index, short: true), trailing: EmptyView(), second: notes)
            rows(index, inline: EmptyView(), trailing: EmptyView(), second: legend(index, short: true))
        }
    }

    private func rows<Inline: View, Trailing: View, Second: View>(_ index: Int?, inline: Inline, trailing: Trailing,
                                                                   second: Second) -> some View {
        VStack(alignment: .leading, spacing: TileText.rowSpacing) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                LineStrut(font: valueFont)
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    titleAndValue(index)
                    inline
                }
                Spacer(minLength: 16)
                trailing
            }
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                LineStrut(font: .callout)
                second
                Spacer(minLength: 12)
                if let top { EdgeLabel(text: top) }
            }
        }
    }

    private func value(_ values: [Double], _ index: Int?) -> Double? {
        guard let index, values.indices.contains(index), values[index].isFinite else { return nil }
        return values[index]
    }

    /// An explicit headline metric first; otherwise stacked charts lead with their total and single-series charts
    /// with their value. Other charts have no headline: the legend speaks, never just the first series.
    private func headline(_ index: Int?) -> String? {
        if let key = lane.headlineKey {
            if let s = series.first(where: { $0.id == key }) { return value(s.values, index).map(lane.value) ?? Fmt.dash }
            return external.flatMap { value($0, index) }.map(lane.value) ?? Fmt.dash
        }
        if lane.stacked {
            let parts = series.compactMap { value($0.values, index) }
            return parts.isEmpty ? Fmt.dash : lane.value(parts.reduce(0, +))
        }
        if series.count <= 1 { return series.first.flatMap { value($0.values, index) }.map(lane.value) ?? Fmt.dash }
        return nil
    }

    /// Series listed in the legend: all of them, except one already shown as the headline.
    private var legendSeries: [ChartSeries] {
        guard series.count > 1 else { return [] }
        return series.filter { $0.id != lane.headlineKey }
    }

    private func titleAndValue(_ index: Int?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            TileTitle(title: lane.title, destination: lane.destination)
            if let headline = headline(index) {
                ReservedText(headline, template: lane.axis.template, alignment: .leading)
                    .font(valueFont)
                    .monospacedDigit()
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private func legend(_ index: Int?, short: Bool) -> some View {
        if !legendSeries.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                ForEach(legendSeries) { s in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        SeriesSwatch(color: s.color, dashed: s.dashed, filled: lane.stacked || (lane.mirrored && s.fill))
                        Text(short ? s.short ?? s.name : s.name).foregroundStyle(.secondary)
                        ReservedText(value(s.values, index).map(lane.value) ?? Fmt.dash, template: lane.axis.template)
                            .monospacedDigit()
                    }
                }
            }
            .font(.callout)
            .lineLimit(1)
        }
    }

    @ViewBuilder
    private var notes: some View {
        if !lane.notes.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                ForEach(lane.notes) { note in
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(note.label).foregroundStyle(.secondary)
                        ReservedText(note.value, template: note.template ?? note.value)
                            .monospacedDigit()
                            .foregroundStyle(note.tint ?? .primary)
                    }
                }
            }
            .font(.callout)
            .lineLimit(1)
            // Notes are live values; while the pointer reads the past they step aside rather than mix two moments.
            .opacity(hover.fraction == nil ? 1 : 0)
        }
    }
}

/// A tile's title. On the Overview it opens the component's page.
struct TileTitle: View {
    @Environment(AppNavigation.self) private var navigation
    let title: String
    var destination: Page?

    var body: some View {
        Group {
            if let destination {
                Button { navigation.page = destination } label: {
                    HStack(spacing: 3) {
                        Text(title)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
                .help("\(destination.title) 보기")
            } else {
                Text(title)
            }
        }
        .font(.headline)
    }
}

/// The time span the tile shows ("1분") or, while the pointer is over the group, the moment under it; the plot's
/// bottom value at the end.
private struct TileFooter: View {
    let frame: HistoryFrame
    let hover: HoverModel
    let bottom: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ChartMoment(frame: frame, hover: hover)
            Spacer(minLength: 8)
            if let bottom { EdgeLabel(text: bottom) }
        }
        .font(TileText.footerFont)
        .foregroundStyle(.secondary)
        .frame(height: TileText.footerHeight)
    }
}

/// "1분", or "14:03:22 · 12초 전" for the sample under the pointer ("기록 없음" where nothing was recorded).
struct ChartMoment: View {
    let frame: HistoryFrame
    let hover: HoverModel

    var body: some View {
        if let cursor = hover.cursor(start: frame.start, end: frame.end) {
            if let i = hoveredIndex(frame.times, cursor: cursor, interval: frame.interval) {
                Text("\(Fmt.clockTime(frame.times[i])) · \(Fmt.relativeTime(frame.end - frame.times[i]))")
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)
                    .monospacedDigit()
            } else {
                Text("\(Fmt.clockTime(cursor)) · 기록 없음").monospacedDigit()
            }
        } else {
            Text(frame.title)
        }
    }
}

/// A plot's edge value, written just outside its top-right or bottom-right corner.
struct EdgeLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
    }
}

/// Invisible text giving a row the height and baseline of `font`, so rows with and without a large value line up.
struct LineStrut: View {
    let font: Font

    var body: some View {
        Text("0").font(font).fixedSize().frame(width: 0).hidden()
    }
}

/// A plot with nothing recorded in it: the same well, gridlines and frame as the others, so an empty tile keeps their
/// look and height.
struct EmptyPlot: View {
    let window: Double
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Canvas { context, size in
            let pixels = PixelGrid(displayScale)
            let plot = CGRect(x: 0, y: 0, width: max(1, pixels.floor(size.width)), height: max(1, pixels.floor(size.height)))
            PlotChrome.well(&context, plot)
            PlotChrome.grid(&context, plot, xs: PlotChrome.tickXs(plot, window: max(1, window)), ys: [plot.midY], pixels: pixels)
            PlotChrome.border(&context, plot, pixels: pixels)
        }
        .overlay(Text("기록 없음").font(.callout).foregroundStyle(.secondary))
    }
}

/// Legend key drawn like its series: a short solid or dashed stroke, or a filled square for areas.
struct SeriesSwatch: View {
    let color: Color
    var dashed = false
    var filled = false

    var body: some View {
        Canvas { context, size in
            if filled {
                context.fill(Path(roundedRect: CGRect(x: 2, y: 0, width: size.height, height: size.height), cornerRadius: 2),
                             with: .color(color))
            } else {
                var line = Path()
                line.move(to: CGPoint(x: 0, y: size.height / 2))
                line.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2, dash: dashed ? [3, 2] : []))
            }
        }
        .frame(width: 12, height: 8)
        .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 0.5 }
        .accessibilityHidden(true)
    }
}

struct TimeRangePicker: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Picker("기간", selection: $settings.chartWindow) {
            ForEach(TimeRange.allCases) { range in
                Text(range.title).tag(range.rawValue)
            }
        }
        .pickerStyle(.segmented)
        .help("그래프 기간 (⌥⌘1–5)")
    }
}

/// Top processes from the privileged helper. Hidden while unavailable; the page's single notice explains why.
struct TopProcessesSection: View {
    enum Sort { case cpu, memory }
    @Environment(MonitorStore.self) private var store
    @Environment(AppNavigation.self) private var navigation
    let sort: Sort
    var limit = 8
    /// Show the helper notice here when this section is the page's only helper-dependent content.
    var showsNotice = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.group) {
            if let processes = store.snapshot.processes {
                let top = Array((sort == .cpu ? processes.sorted { $0.cpu > $1.cpu }
                                              : processes.sorted { $0.memory > $1.memory }).prefix(limit))
                SectionHeader(title: sort == .cpu ? String(localized: "CPU 사용량 상위 프로세스") : String(localized: "메모리 사용량 상위 프로세스")) {
                    Button("모든 프로세스") { navigation.page = .processes }
                        .buttonStyle(.link)
                        .font(.callout)
                }
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: Space.row) {
                    GridRow {
                        Text("프로세스")
                        Text("사용자")
                        Text(sort == .cpu ? "CPU" : String(localized: "메모리")).gridColumnAlignment(.trailing)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    ForEach(top) { p in
                        GridRow {
                            Text(p.name).lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .help(p.name)
                            Text(p.user).foregroundStyle(.secondary).lineLimit(1)
                            Text(sort == .cpu ? Fmt.percentValue(p.cpu, decimals: 1) : Fmt.bytes(p.memory))
                                .monospacedDigit()
                        }
                    }
                }
            } else if store.helperConnected {
                SectionHeader(sort == .cpu ? String(localized: "CPU 사용량 상위 프로세스") : String(localized: "메모리 사용량 상위 프로세스"))
                Text("불러오는 중…").foregroundStyle(.secondary)
            } else if showsNotice {
                HelperNotice(message: String(localized: "권한 헬퍼 필요"))
            }
        }
        .onAppear { store.processConsumers += 1 }
        .onDisappear { store.processConsumers -= 1 }
    }
}

/// One quantity with its own value axis and time axis, for narrow places such as the Sensors inspector.
struct SingleHistoryChart: View {
    @Environment(MonitorStore.self) private var store
    @Environment(AppSettings.self) private var settings
    let spec: LaneSpec
    var height: CGFloat = 200
    @State private var hover = HoverModel()

    var body: some View {
        let _ = store.tick
        let frame = HistoryFrame(store: store, window: settings.chartWindow)
        let idleIsGap = spec.axis == .frequency || spec.axis == .frequencyMHz
        let series = spec.series.map { s in
            var values = store.history.values(s.key, window: frame.window)
            if idleIsGap { values = values.map { $0 > 0 ? $0 : .nan } }
            return ChartSeries(id: s.key, name: s.name, color: s.color, values: values, fill: s.fill, dashed: s.dashed, peak: s.peak)
        }
        let scale = LaneScale.make(series: series.map(\.values), yRange: spec.yRange, minYMax: spec.minYMax,
                                   binary: spec.binary, fitted: spec.fitted, axis: spec.axis)
        VStack(alignment: .leading, spacing: LaneChart.labelOverhang) {
            HoverReadout(frame: frame, series: series, hover: hover, format: spec.value)
            LaneChart(times: frame.times, series: series, start: frame.start, end: frame.end, scale: scale,
                      axisKind: spec.axis, references: spec.references,
                      gapLimit: frame.gapLimit, interval: frame.interval, hover: hover, accessibilityText: spec.value)
                .frame(height: height)
            TimeAxis(start: frame.start, end: frame.end)
                .padding(.trailing, LaneChart.gutter)
        }
    }
}

/// "14:03:22 · 12초 전 · 66.5°C" above a single chart while the pointer is over it.
private struct HoverReadout: View {
    let frame: HistoryFrame
    let series: [ChartSeries]
    let hover: HoverModel
    let format: (Double) -> String

    var body: some View {
        let text: String = {
            guard let cursor = hover.cursor(start: frame.start, end: frame.end) else { return " " }
            guard let i = hoveredIndex(frame.times, cursor: cursor, interval: frame.interval), let s = series.first,
                  s.values.indices.contains(i), s.values[i].isFinite else { return String(localized: "\(Fmt.clockTime(cursor)) · 기록 없음") }
            return "\(Fmt.clockTime(frame.times[i])) · \(Fmt.relativeTime(frame.end - frame.times[i])) · \(format(s.values[i]))"
        }()
        Text(text)
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(height: 14, alignment: .leading)
    }
}
