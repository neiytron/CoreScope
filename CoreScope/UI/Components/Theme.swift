import SwiftUI
import AppKit

/// One stable system color per quantity, shared by the window, popover and menu bar.
/// System colors adapt to light/dark appearance and Increase Contrast. Text stays neutral;
/// color identifies chart series and states only.
/// Color roles. Each quantity keeps one identity hue everywhere (window, popover, menu bar): CPU blue,
/// GPU purple, memory green … Restraint comes from marks, not from swapping hues: only a page's main quantity
/// is drawn in its hue (and filled when it has a true zero); supporting charts and sub-series are `neutral`
/// lines, maxima are dashed `total`, and the user's accent color is never used for data.
struct MetricColor {
    let ns: NSColor
    var color: Color { Color(nsColor: ns) }

    static let neutral = MetricColor(ns: ChartStyle.dynamicInk(light: 0.7, dark: 0.7)) // supporting series
    static let cpu = MetricColor(ns: .systemBlue)            // CPU, user time, performance clusters
    static let cpuSystem = MetricColor(ns: .systemRed)       // system time (Activity Monitor convention)
    static let efficiency = MetricColor(ns: .systemTeal)     // efficiency cluster
    static let superCore = MetricColor(ns: ChartStyle.gold)  // Super cluster (M5 family)
    static let gpu = MetricColor(ns: .systemPurple)
    static let memoryApp = MetricColor(ns: .systemGreen)
    static let memoryWired = MetricColor(ns: .systemOrange)
    static let memoryCompressed = MetricColor(ns: .systemPink)
    static let memoryCached = MetricColor(ns: .systemGray)
    static let swap = MetricColor(ns: .systemIndigo)
    static let total = MetricColor(ns: .secondaryLabelColor) // totals (system power, maxima)
    static let ane = MetricColor(ns: .systemMint)
    static let dram = MetricColor(ns: .systemBrown)
    static let received = MetricColor(ns: .systemBlue)       // network in / disk read
    static let sent = MetricColor(ns: .systemRed)            // network out / disk write
    static let fan = MetricColor(ns: .systemGray)

    static func cluster(_ kind: CoreKind) -> MetricColor {
        switch kind {
        case .superCore: return .superCore
        case .efficiency: return .efficiency
        case .performance, .other: return .cpu
        }
    }
}

/// State colors (thermal, pressure, >90% usage). Never used for decoration.
enum LevelColor {
    static func ns(_ fraction: Double) -> NSColor {
        switch fraction {
        case ..<0.6: return .systemGreen
        case ..<0.8: return .systemYellow
        case ..<0.9: return .systemOrange
        default: return .systemRed
        }
    }

    static func temperatureFraction(_ celsius: Double?) -> Double {
        guard let celsius else { return 0 }
        return min(1, max(0, (celsius - 35) / (100 - 35)))
    }

    static func pressure(_ level: Int) -> Color {
        switch level {
        case 4: return .red
        case 2: return .orange
        default: return .green
        }
    }

    static func pressureTitle(_ level: Int) -> String {
        switch level {
        case 4: return String(localized: "위험")
        case 2: return String(localized: "경고")
        default: return String(localized: "정상")
        }
    }
}

/// Spacing scale used by every page.
enum Space {
    static let pageWidth: CGFloat = 760 // the fixed content column of every dashboard page
    static let pageH: CGFloat = 32      // smallest margin beside the column
    static let pageV: CGFloat = 24      // content inset, top/bottom
    static let section: CGFloat = 32    // between sections
    static let group: CGFloat = 12      // heading to content, related blocks
    static let row: CGFloat = 6         // rows inside a group
    static let stat: CGFloat = 32       // between side-by-side values
    static let sidebarMin: CGFloat = 200
    /// Width of an always-visible (legacy) scroll bar, kept free beside the column at the narrowest window.
    static let scrollerReserve: CGFloat = 16

    /// Narrowest detail area that still shows the whole column with its margins.
    static var detailMinWidth: CGFloat { pageWidth + 2 * pageH + scrollerReserve }
}

/// Every dashboard page: one fixed-width column centred in the window, with the same margins on every page,
/// so nothing stretches or reflows when the window is resized.
struct PageColumn<Content: View>: View {
    var spacing: CGFloat = Space.section
    @ViewBuilder var content: Content

    var body: some View {
        // The margin is taken from the whole detail area rather than the scroll view's content width, so the column
        // sits at the same place on every page whether or not a scroll bar is showing.
        GeometryReader { outer in
            ScrollView {
                VStack(alignment: .leading, spacing: spacing) {
                    content
                }
                .frame(width: Space.pageWidth, alignment: .leading)
                .padding(.leading, max(Space.pageH, ((outer.size.width - Space.pageWidth) / 2).rounded()))
                .padding(.vertical, Space.pageV)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

extension View {
    /// Full-height content (a table) at the page column's width and position: centred in the detail area, so it lines
    /// up with the dashboard pages and keeps its width when the window grows. Narrower areas (an open inspector) get
    /// the whole width.
    func pageColumnWidth() -> some View {
        frame(maxWidth: Space.pageWidth, maxHeight: .infinity)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Plot colours. Each is a dynamic colour, resolved for the appearance at draw time (light, dark, Increase Contrast).
/// Not `NSColor.labelColor.withAlphaComponent(_:)`: that returns a fixed sRGB colour of whatever appearance is current
/// when the static is first read, so after a light/dark switch the frame and grid vanish into the page.
enum ChartStyle {
    /// The plot well, just enough to set the plot apart from the page: black 3.5 % on white = #F6F6F6,
    /// white 3 % on #1E1E1E = #252525.
    static let plotFill = ink(light: 0.035, dark: 0.03)
    /// The frame of every plot and the zero line of a mirrored lane, one device pixel. Over the well: #C5C5C5 / #555555.
    static let plotBorder = ink(light: 0.20, dark: 0.22)
    /// Gridlines inside the frame, one device pixel. Over the well: #E2E2E2 / #393939.
    static let grid = ink(light: 0.08, dark: 0.09)
    /// Dashed reference values (a cluster's maximum clock), one device pixel.
    static let reference = ink(light: 0.35, dark: 0.38)

    static func ink(light: CGFloat, dark: CGFloat) -> Color { Color(nsColor: dynamicInk(light: light, dark: dark)) }

    /// Black in light appearances and white in dark ones at the given opacity, doubled (up to opaque) with Increase Contrast.
    /// Gold of the Super cores: rich on light backgrounds (about as strong there as the system teal and orange; any
    /// darker and it turns brown), luminous on dark ones, and dark enough for 3:1 with Increase Contrast.
    static let gold = NSColor(name: nil) { appearance in
        switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
        case .darkAqua?: return NSColor(srgbRed: 1, green: 0.784, blue: 0.239, alpha: 1)
        case .accessibilityHighContrastDarkAqua?: return NSColor(srgbRed: 1, green: 0.855, blue: 0.45, alpha: 1)
        case .accessibilityHighContrastAqua?: return NSColor(srgbRed: 0.545, green: 0.353, blue: 0, alpha: 1)
        default: return NSColor(srgbRed: 0.89, green: 0.608, blue: 0, alpha: 1)
        }
    }

    static func dynamicInk(light: CGFloat, dark: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua?: return NSColor(white: 1, alpha: dark)
            case .accessibilityHighContrastDarkAqua?: return NSColor(white: 1, alpha: min(1, dark * 2))
            case .accessibilityHighContrastAqua?: return NSColor(white: 0, alpha: min(1, light * 2))
            default: return NSColor(white: 0, alpha: light)
            }
        }
    }
}

/// Live text that keeps the width of a template, so neighbours don't move as digits change.
struct ReservedText: View {
    let text: String
    let template: String
    var alignment: Alignment

    init(_ text: String, template: String, alignment: Alignment = .trailing) {
        self.text = text
        self.template = template
        self.alignment = alignment
    }

    var body: some View {
        ZStack(alignment: alignment) {
            Text(template).hidden()
            Text(text)
        }
    }
}

/// One live value with its label above it. Type ramp: the page's single most important value uses
/// `.prominent` (title), other values `.standard` (title3); labels and details are secondary subheadline.
struct Stat: View {
    enum Emphasis { case prominent, standard }

    let label: String
    let value: String
    var detail: String?
    var emphasis: Emphasis = .standard
    /// Reserves width for typical values (see `Fmt.Axis.template`).
    var template: String?
    /// Ties the value to a chart series of the same color.
    var color: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                if let color {
                    Circle().fill(color).frame(width: 7, height: 7)
                }
                Text(label)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            ReservedText(value, template: template ?? value, alignment: .leading)
                .font(emphasis == .prominent ? .title : .title3)
                .monospacedDigit()
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Lays children out left to right at their natural width and wraps to a new line when the row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = Space.stat
    var lineSpacing: CGFloat = 14

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += line + lineSpacing
                x = 0
                line = 0
            }
            widest = max(widest, x + size.width)
            x += size.width + spacing
            line = max(line, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += line + lineSpacing
                x = bounds.minX
                line = 0
            }
            view.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

/// Labelled facts in the Get Info arrangement: trailing-aligned secondary labels, leading-aligned values.
struct PropertyList: View {
    struct Item: Identifiable {
        var id: String { label }
        let label: String
        let value: String

        init(_ label: String, _ value: String) {
            self.label = label
            self.value = value
        }
    }

    let items: [Item]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 5) {
            ForEach(items) { item in
                GridRow {
                    Text(item.label)
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                    Text(item.value)
                        .monospacedDigit()
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.callout)
    }
}

struct SectionHeader<Trailing: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.headline)
            if let detail {
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(_ title: String, detail: String? = nil) {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}

/// The single, slim notice shown on a page whose data partly depends on the privileged helper.
struct HelperNotice: View {
    @Environment(MonitorStore.self) private var store
    @Environment(AppActions.self) private var actions
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock")
                .foregroundStyle(.secondary)
            Text(message)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HelperActionButton()
            Spacer(minLength: 0)
        }
        .font(.callout)
    }
}

/// "헬퍼 설치…" / "재설치…" depending on state; nothing while connecting.
struct HelperActionButton: View {
    @Environment(MonitorStore.self) private var store
    @Environment(AppActions.self) private var actions

    var body: some View {
        switch store.helperState {
        case .notInstalled:
            Button("헬퍼 설치…") { actions.installHelper() }
                .controlSize(.small)
                .disabled(actions.helperBusy)
        case .unreachable:
            Button("재설치…") { actions.installHelper() }
                .controlSize(.small)
                .disabled(actions.helperBusy)
        case .connecting, .connected:
            EmptyView()
        }
    }
}

struct StackedSegment: Identifiable {
    var id: String { label }
    let label: String
    let value: Double
    let color: Color
}

/// Flat horizontal stacked bar (memory composition).
struct StackedBar: View {
    let segments: [StackedSegment]
    let total: Double
    var height: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 1) {
                ForEach(segments) { segment in
                    if segment.value > 0 {
                        Rectangle()
                            .fill(segment.color)
                            .frame(width: max(1, geo.size.width * segment.value / max(total, 1)))
                    }
                }
                Spacer(minLength: 0)
            }
            .background(Color(nsColor: .quaternaryLabelColor))
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(segments.map { "\($0.label) \(Fmt.bytes($0.value))" }.joined(separator: ", "))
    }
}

/// Flat proportion bar for ranked lists.
struct MeterBar: View {
    let fraction: Double
    var color: Color = .accentColor
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(nsColor: .quaternaryLabelColor))
                Capsule()
                    .fill(color)
                    .frame(width: max(height, geo.size.width * min(1, max(0, fraction))))
                    .opacity(fraction > 0.001 ? 1 : 0)
            }
        }
        .frame(height: height)
    }
}

/// Capacity (memory, battery, volumes) as a native gauge.
struct CapacityBar: View {
    let fraction: Double
    var tint: Color = .accentColor

    var body: some View {
        Gauge(value: min(1, max(0, fraction))) { EmptyView() }
            .gaugeStyle(.linearCapacity)
            .tint(fraction > 0.9 ? .red : tint)
            .labelsHidden()
    }
}

/// Where each core's bar goes: one slot per core plus half a slot between clusters, the bar centred in its slot and
/// never wider than `maxBar`, so 4 and 56 cores both fill the plot without slabs or crowding.
struct CoreBarSlot {
    let core: CoreSample
    /// Bar edges, on whole device pixels.
    let bar: ClosedRange<CGFloat>
    let startsCluster: Bool

    static func layout(_ groups: [[CoreSample]], width: CGFloat, maxBar: CGFloat, pixels: PixelGrid) -> (slots: [CoreBarSlot], pitch: CGFloat) {
        let groups = groups.filter { !$0.isEmpty }
        let count = groups.reduce(0) { $0 + $1.count }
        guard count > 0, width > 0 else { return ([], 0) }
        let pitch = width / (CGFloat(count) + 0.5 * CGFloat(groups.count - 1))
        let barWidth = max(pixels.pixel, pixels.floor(min(maxBar, pitch * 0.8)))
        var x: CGFloat = 0
        var slots: [CoreBarSlot] = []
        for (g, group) in groups.enumerated() {
            if g > 0 { x += pitch / 2 }
            for (i, core) in group.enumerated() {
                let left = pixels.floor(x + (pitch - barWidth) / 2)
                slots.append(CoreBarSlot(core: core, bar: left...(left + barWidth), startsCluster: i == 0))
                x += pitch
            }
        }
        return (slots, pitch)
    }
}

/// Current load of every core: one bar per core inside the charts' framed well, clusters apart, core numbers in a row
/// below the plot (in a tile, the row where the other tiles write their time span).
struct CoreBars: View {
    /// Cores grouped by cluster, in display order (`coreGroups`).
    let groups: [[CoreSample]]
    var plotHeight: CGFloat = 52
    var maxBar: CGFloat = 48
    /// Space between the plot and the row of core numbers, and that row's height.
    var numbersGap: CGFloat = 1
    var numbersHeight: CGFloat = 14
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Canvas { context, size in
            let pixels = PixelGrid(displayScale)
            let plot = CGRect(x: 0, y: 0, width: max(1, pixels.floor(size.width)), height: plotHeight)
            let layout = CoreBarSlot.layout(groups, width: plot.width, maxBar: maxBar, pixels: pixels)
            PlotChrome.well(&context, plot)
            PlotChrome.grid(&context, plot, xs: [], ys: [plot.midY], pixels: pixels)

            // Bars stand on the bottom edge; heights on whole device pixels, an idle core draws nothing.
            let inner = plot.insetBy(dx: pixels.pixel, dy: pixels.pixel)
            for slot in layout.slots {
                let h = pixels.floor(CGFloat(min(1, max(0, slot.core.load.total))) * inner.height)
                guard h > 0 else { continue }
                context.fill(Path(CGRect(x: slot.bar.lowerBound, y: inner.maxY - h,
                                         width: slot.bar.upperBound - slot.bar.lowerBound, height: h)),
                             with: .color(MetricColor.cluster(slot.core.kind).color))
            }
            PlotChrome.border(&context, plot, pixels: pixels)

            // Core numbers under their bars: all of them when they fit, otherwise every n-th of each cluster, starting
            // with the cluster's first core; never two numbers closer than 3 pt.
            let labels = layout.slots.map { context.resolve(Text("\($0.core.id)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)) }
            let widths = labels.map { $0.measure(in: size).width }
            let every = max(1, Int((((widths.max() ?? 0) + 4) / max(1, layout.pitch)).rounded(.up)))
            var index = 0
            var lastEnd = -CGFloat.infinity
            for (i, slot) in layout.slots.enumerated() {
                index = slot.startsCluster ? 0 : index + 1
                let center = (slot.bar.lowerBound + slot.bar.upperBound) / 2
                guard index % every == 0, center - widths[i] / 2 >= lastEnd + 3 else { continue }
                context.draw(labels[i], at: CGPoint(x: center, y: plot.maxY + numbersGap + numbersHeight / 2), anchor: .center)
                lastEnd = center + widths[i] / 2
            }
        }
        .frame(height: plotHeight + numbersGap + numbersHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("코어별 사용률")
        .accessibilityValue(groups.joined().map { String(localized: "코어 \($0.id) \(Fmt.percent($0.load.total))") }.joined(separator: ", "))
    }
}

/// Swatches naming the cluster colours used by `CoreBars`, for the clusters present.
struct CoreLegend: View {
    let cores: [CoreSample]
    /// Short cluster names ("성능"), for narrow places such as the popover.
    var short = false

    var body: some View {
        let kinds = CoreKind.displayOrder.filter { kind in kind != .other && cores.contains { $0.kind == kind } }
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            ForEach(kinds, id: \.self) { kind in
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    SeriesSwatch(color: MetricColor.cluster(kind).color, filled: true)
                    Text(short ? clusterShortTitle(kind) : clusterTitle(kind)).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
}
