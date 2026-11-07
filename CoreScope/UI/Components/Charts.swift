import SwiftUI

struct ChartSeries: Identifiable {
    let id: String
    let name: String
    let color: Color
    var values: [Double]
    var fill: Bool = true
    var dashed: Bool = false
    /// Keep each pixel column's maximum instead of its mean, so short spikes survive long ranges.
    var peak: Bool = false
    var weight: CGFloat = 1.5
    /// Legend name in a narrow tile ("성능" for "성능 코어").
    var short: String?
}

/// Where the pointer is on a group of charts. Only the hover overlays, headers and footers read it,
/// so moving the pointer never re-runs the data path or redraws the plotted series.
@Observable
final class HoverModel {
    /// Position across the plots, 0 at the left edge and 1 at "지금"; nil when the pointer is elsewhere. Kept as a
    /// fraction rather than a time, so the hovered moment stays under a resting pointer while new samples arrive.
    var fraction: Double?

    /// The moment under the pointer in a window.
    func cursor(start: Double, end: Double) -> Double? {
        fraction.map { start + $0 * (end - start) }
    }
}

/// Vertical scale of one lane, computed once so the plot, its axis labels and its header agree.
struct LaneScale: Equatable {
    let yMin: Double
    let yMax: Double

    var mid: Double { (yMin + yMax) / 2 }
    var step: Double { (yMax - yMin) / 2 }
    var startsAtZero: Bool { yMin == 0 }
    /// Mirrored lanes run from −top to top with zero in the middle.
    var isMirrored: Bool { yMin < 0 && yMin == -yMax }

    /// - `yRange`: a fixed physical range (usage 0–100 %, clock 0–maximum, memory 0–installed).
    /// - `fitted`: a rounded band around the data for quantities that never approach zero (temperature,
    ///   voltage, current). The band's baseline is labelled, so it cannot be read as starting at zero.
    /// - otherwise: zero to a "nice" ceiling above the data, never below `minYMax`.
    static func make(series: [[Double]], yRange: ClosedRange<Double>?, minYMax: Double, binary: Bool,
                     fitted: Bool = false, axis: Fmt.Axis = .plain) -> LaneScale {
        if let yRange { return LaneScale(yMin: yRange.lowerBound, yMax: yRange.upperBound) }
        let values = series.flatMap { $0 }.filter(\.isFinite)
        if fitted {
            guard let lo = values.min(), let hi = values.max() else { return LaneScale(yMin: 0, yMax: max(1, minYMax)) }
            if axis == .temperature {
                // 10° steps in display units, so °F bands get round labels as well; at least 20° tall.
                let lower = max(0, floor((Fmt.convertTemperature(lo) - 2) / 10) * 10)
                var upper = ceil((Fmt.convertTemperature(hi) + 2) / 10) * 10
                if upper - lower < 20 { upper = lower + 20 }
                return LaneScale(yMin: Fmt.celsius(fromDisplay: lower), yMax: Fmt.celsius(fromDisplay: upper))
            }
            // Other fitted quantities: a band at least 2 % of the value tall, on round steps.
            let span = max(hi - lo, 0.02 * max(abs(hi), abs(lo)), 1e-6)
            let step = niceDecimal(span / 2, ladder: [1, 2, 5, 10])
            let lower = floor(lo / step) * step
            var upper = lower + 2 * step
            while upper < hi { upper += step }
            return LaneScale(yMin: lower, yMax: upper)
        }
        let top = values.max() ?? 0
        return LaneScale(yMin: 0, yMax: niceCeiling(max(minYMax, top * 1.08), binary: binary))
    }

    /// A short ladder (1, 2, 3, 5, 10 × 10ⁿ) keeps the scale from flipping between close values.
    static func niceCeiling(_ value: Double, binary: Bool) -> Double {
        guard value > 0, value.isFinite else { return 1 }
        if binary && value >= 1024 {
            var unit = 1.0
            while value / unit >= 1024 { unit *= 1024 }
            // 560 MiB rounds up to 1 GiB, never to "1000 MB".
            let n = niceDecimal(value / unit, ladder: [1, 2, 3, 5, 10])
            return (n >= 1000 ? 1024 : n) * unit
        }
        return niceDecimal(value, ladder: [1, 2, 3, 5, 10])
    }

    static func niceDecimal(_ value: Double, ladder: [Double]) -> Double {
        let base = pow(10, floor(log10(value)))
        for step in ladder where value <= step * base * (1 + 1e-9) {
            return step * base
        }
        return 10 * base
    }
}

/// Remembers each auto-scaled lane's top so the scale grows at once but shrinks only after the data has stayed
/// below half of it for ten seconds: the axis no longer flips between neighbouring values every update.
final class ScaleMemory {
    private var tops: [String: (top: Double, lowSince: Double?)] = [:]

    func settle(_ id: String, proposed: LaneScale, dataMax: Double, now: Double) -> LaneScale {
        guard proposed.startsAtZero || proposed.isMirrored else { return proposed }
        guard let memory = tops[id] else {
            tops[id] = (proposed.yMax, nil)
            return proposed
        }
        if proposed.yMax >= memory.top {
            tops[id] = (proposed.yMax, nil)
            return proposed
        }
        if dataMax < memory.top * 0.5 {
            let since = memory.lowSince ?? now
            if now - since >= 10 {
                tops[id] = (proposed.yMax, nil)
                return proposed
            }
            tops[id] = (memory.top, since)
        } else {
            tops[id] = (memory.top, nil)
        }
        return LaneScale(yMin: proposed.isMirrored ? -memory.top : 0, yMax: memory.top)
    }
}

/// Stacks series cumulatively (NaN counts as zero once any layer has data).
func stackedValues(_ series: [ChartSeries]) -> [[Double]] {
    guard let count = series.map(\.values.count).max() else { return [] }
    var running = [Double](repeating: 0, count: count)
    var result: [[Double]] = []
    for s in series {
        var layer = [Double](repeating: .nan, count: count)
        for i in 0..<count {
            let v = i < s.values.count ? s.values[i] : .nan
            if v.isFinite { running[i] += v }
            layer[i] = v.isFinite || running[i] > 0 ? running[i] : .nan
        }
        result.append(layer)
    }
    return result
}

/// The sample a pointer position stands for, or nil when no sample was recorded near it (before recording
/// began, or across a sleep gap). Readouts then say "기록 없음" instead of borrowing a distant sample.
func hoveredIndex(_ times: [Double], cursor: Double?, interval: Double) -> Int? {
    guard let cursor, let i = nearestIndex(times, to: cursor) else { return nil }
    return abs(times[i] - cursor) <= max(1.5 * interval, 2) ? i : nil
}

/// Index of the sample closest to `time`.
func nearestIndex(_ times: [Double], to time: Double) -> Int? {
    guard !times.isEmpty else { return nil }
    var lo = 0, hi = times.count - 1
    while lo < hi {
        let mid = (lo + hi) / 2
        if times[mid] < time { lo = mid + 1 } else { hi = mid }
    }
    if lo > 0 && abs(times[lo - 1] - time) < abs(times[lo] - time) { lo -= 1 }
    return lo
}

/// Device-pixel arithmetic. A one-pixel line is centred on a device pixel, so it is crisp at 1× and 2×.
struct PixelGrid {
    let scale: CGFloat
    init(_ displayScale: CGFloat) { scale = max(1, displayScale) }
    var pixel: CGFloat { 1 / scale }
    /// Centre of the device pixel that contains `v`.
    func crisp(_ v: CGFloat) -> CGFloat { (v * scale).rounded(.down) / scale + pixel / 2 }
    /// `v` rounded down to whole device pixels.
    func floor(_ v: CGFloat) -> CGFloat { (v * scale).rounded(.down) / scale }
}

/// What every plot draws the same way: the well, the gridlines, the frame and the value labels.
enum PlotChrome {
    static func well(_ context: inout GraphicsContext, _ plot: CGRect) {
        context.fill(Path(plot), with: .color(ChartStyle.plotFill))
    }

    /// Vertical gridlines at `xs` and horizontal ones at `ys`, one device pixel wide. Positions on the frame are skipped.
    static func grid(_ context: inout GraphicsContext, _ plot: CGRect, xs: [CGFloat], ys: [CGFloat], pixels: PixelGrid) {
        var path = Path()
        for x in xs where x > plot.minX + 1 && x < plot.maxX - 1 {
            let x = pixels.crisp(x)
            path.move(to: CGPoint(x: x, y: plot.minY))
            path.addLine(to: CGPoint(x: x, y: plot.maxY))
        }
        for y in ys where y > plot.minY + 1 && y < plot.maxY - 1 {
            let y = pixels.crisp(y)
            path.move(to: CGPoint(x: plot.minX, y: y))
            path.addLine(to: CGPoint(x: plot.maxX, y: y))
        }
        context.stroke(path, with: .color(ChartStyle.grid), lineWidth: pixels.pixel)
    }

    /// The frame, drawn after the data so the plot's edges stay crisp under filled areas.
    static func border(_ context: inout GraphicsContext, _ plot: CGRect, pixels: PixelGrid) {
        context.stroke(Path(plot.insetBy(dx: pixels.pixel / 2, dy: pixels.pixel / 2)),
                       with: .color(ChartStyle.plotBorder), lineWidth: pixels.pixel)
    }

    /// A value label in the trailing gutter: vertically centred on its line, starting `gap` after the plot. A label
    /// wider than the gutter is right-aligned to the canvas edge instead of being cut off.
    static func label(_ context: inout GraphicsContext, _ string: String, y: CGFloat, plot: CGRect, canvasWidth: CGFloat,
                      gap: CGFloat = 6) {
        let text = context.resolve(Text(string).font(.caption2.monospacedDigit()).foregroundStyle(.secondary))
        let width = text.measure(in: CGSize(width: 400, height: 100)).width
        context.draw(text, at: CGPoint(x: min(plot.maxX + gap, canvasWidth - width), y: y), anchor: .leading)
    }

    /// x of each time-axis tick inside `plot` ("지금" is the right edge), so plots and the axis share one grid.
    static func tickXs(_ plot: CGRect, window: Double) -> [CGFloat] {
        TimeAxis.tickOffsets(window: window).map { plot.maxX - plot.width * CGFloat($0 / window) }
    }
}

/// Geometry shared by a lane's data layer and its hover overlay.
struct LaneGeometry {
    let start: Double
    let end: Double
    let scale: LaneScale

    func x(_ t: Double, in plot: CGRect) -> CGFloat {
        plot.minX + CGFloat((t - start) / max(1, end - start)) * plot.width
    }

    /// 0 is `yMin`, 1 is `yMax`. The limits fall on the centres of the frame's pixel rows, so a flat line at a limit
    /// lies on the frame instead of half outside it.
    func y(fraction f: Double, in plot: CGRect, pixel: CGFloat) -> CGFloat {
        plot.maxY - pixel / 2 - CGFloat(min(1.02, max(-0.02, f))) * (plot.height - pixel)
    }

    func y(_ v: Double, in plot: CGRect, pixel: CGFloat) -> CGFloat {
        y(fraction: (v - scale.yMin) / max(1e-9, scale.yMax - scale.yMin), in: plot, pixel: pixel)
    }
}

/// One history chart: a framed plot (well, gridlines at the middle and at the time-axis ticks), flat series and a hover
/// overlay shared with the other charts of the group. With `valueAxis`, value labels are centred on their lines in a
/// trailing gutter (a single chart); chart tiles write the edge values above and below the plot instead, so the plot
/// takes the tile's whole width. The well, frame and grid span the whole window; where nothing was recorded yet the
/// plot is simply empty.
struct LaneChart: View {
    /// Trailing space for value-axis labels. Time axes are inset by the same amount so they line up with the plot.
    static let gutter: CGFloat = 62
    /// Value labels are centred on their lines, so the top and bottom ones reach this far past the plot. The canvas
    /// extends this far above and below the plot; the chart's layout height stays the plot height.
    static let labelOverhang: CGFloat = 6

    let times: [Double]
    let series: [ChartSeries]
    let start: Double
    let end: Double
    let scale: LaneScale
    var stacked = false
    /// The second series is drawn downward from a zero line in the middle (receive above, send below).
    var mirrored = false
    var axisKind: Fmt.Axis = .plain
    /// Dashed lines at meaningful values, such as a cluster's maximum clock.
    var references: [Double] = []
    /// Samples further apart than this (a sleep, App Nap) are not joined by a line.
    var gapLimit: Double = 10
    var interval: Double = 1
    let hover: HoverModel
    /// Formats a value for VoiceOver.
    var accessibilityText: ((Double) -> String)?
    /// Value labels in a trailing gutter. Off in tiles, which write the edge values outside the plot.
    var valueAxis = true
    @Environment(\.displayScale) private var displayScale

    /// The plot inside the canvas, on whole device pixels.
    static func plotRect(in size: CGSize, pixels: PixelGrid, valueAxis: Bool) -> CGRect {
        let gutter = valueAxis ? gutter : 0
        let overhang = valueAxis ? labelOverhang : 0
        return CGRect(x: 0, y: overhang,
                      width: max(1, pixels.floor(size.width - gutter)),
                      height: max(1, pixels.floor(size.height - 2 * overhang)))
    }

    /// The values at the plot's top and bottom edges: "0" for a zero baseline, the band's limit for a fitted one
    /// (temperature) and the send direction's top for a mirrored one.
    static func edgeLabels(_ scale: LaneScale, kind: Fmt.Axis, mirrored: Bool) -> (top: String, bottom: String) {
        func text(_ v: Double) -> String { Fmt.axis(abs(v), step: scale.step, kind: kind, top: abs(scale.yMax)) }
        return (text(scale.yMax), mirrored || !scale.startsAtZero ? text(scale.yMin) : "0")
    }

    /// The values as drawn: cumulative for stacked lanes, negated second series for mirrored ones.
    private var layers: [[Double]] {
        if stacked { return stackedValues(series) }
        if mirrored { return series.enumerated().map { $0.offset == 1 ? $0.element.values.map { -$0 } : $0.element.values } }
        return series.map(\.values)
    }

    var body: some View {
        let layers = layers
        let geometry = LaneGeometry(start: start, end: end, scale: scale)
        GeometryReader { geo in
            let plot = LaneChart.plotRect(in: geo.size, pixels: PixelGrid(displayScale), valueAxis: valueAxis)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in draw(in: &context, size: size, layers: layers, geometry: geometry) }
                LaneHoverOverlay(hover: hover, times: times, layers: layers, colors: series.map(\.color),
                                 geometry: geometry, interval: interval, valueAxis: valueAxis)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point) where point.x <= plot.maxX:
                    hover.fraction = min(1, max(0, Double((point.x - plot.minX) / plot.width)))
                default:
                    hover.fraction = nil
                }
            }
        }
        // The canvas reaches past the plot for the centred top and bottom labels; the layout keeps the plot height.
        .padding(.vertical, valueAxis ? -LaneChart.labelOverhang : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(series.map(\.name).joined(separator: ", "))
        .accessibilityValue(series.compactMap { s in
            s.values.last(where: \.isFinite).map { "\(s.name) \(accessibilityText?($0) ?? Fmt.number($0))" }
        }.joined(separator: ", "))
    }

    /// Polylines with one point per point column (the mean, or the extreme for peak series). NaN and gaps longer than
    /// `gapLimit` break the line; nothing is interpolated across them.
    private func segments(_ values: [Double], plot: CGRect, pixel: CGFloat, peak: Bool, geometry: LaneGeometry) -> [[CGPoint]] {
        var result: [[CGPoint]] = []
        var current: [CGPoint] = []
        var bucket: Int?
        var sum = 0.0, n = 0, top = -Double.infinity, bottom = Double.infinity
        var previous: Double?
        func flush() {
            if let b = bucket, n > 0 {
                // A peak column keeps the extreme furthest from zero (mirrored lanes have negative values).
                let v = peak ? (abs(bottom) > abs(top) ? bottom : top) : sum / Double(n)
                current.append(CGPoint(x: CGFloat(b), y: geometry.y(v, in: plot, pixel: pixel)))
            }
            sum = 0
            n = 0
            top = -.infinity
            bottom = .infinity
        }
        func breakLine() {
            flush()
            bucket = nil
            if !current.isEmpty { result.append(current); current = [] }
        }
        for i in 0..<min(times.count, values.count) {
            let v = values[i]
            if let previous, times[i] - previous > gapLimit { breakLine() }
            previous = times[i]
            guard v.isFinite else {
                breakLine()
                continue
            }
            let column = Int(geometry.x(times[i], in: plot).rounded())
            if column != bucket {
                flush()
                bucket = column
            }
            sum += v
            top = max(top, v)
            bottom = min(bottom, v)
            n += 1
        }
        flush()
        if !current.isEmpty { result.append(current) }
        return result
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, layers: [[Double]], geometry: LaneGeometry) {
        let pixels = PixelGrid(displayScale)
        let px = pixels.pixel
        let plot = LaneChart.plotRect(in: size, pixels: pixels, valueAxis: valueAxis)
        let window = max(1, end - start)
        func y(_ f: Double) -> CGFloat { geometry.y(fraction: f, in: plot, pixel: px) }

        // 1. Well and grid over the whole window, recorded or not. Horizontal lines at the middle (quarters on tall
        //    plots), vertical lines at the time-axis ticks.
        PlotChrome.well(&context, plot)
        let rows = plot.height >= 96 ? 4 : 2
        let gridFractions = (1..<rows).map { Double($0) / Double(rows) }.filter { !(mirrored && $0 == 0.5) }
        PlotChrome.grid(&context, plot, xs: PlotChrome.tickXs(plot, window: window), ys: gridFractions.map(y), pixels: pixels)

        // 2. A mirrored lane's zero line: the baseline of both directions, as strong as the frame and no stronger, so in
        //    the unrecorded part it reads as structure, not as a flat trace.
        let zeroY = pixels.crisp(geometry.y(0, in: plot, pixel: px))
        if mirrored {
            var axis = Path()
            axis.move(to: CGPoint(x: plot.minX, y: zeroY))
            axis.addLine(to: CGPoint(x: plot.maxX, y: zeroY))
            context.stroke(axis, with: .color(ChartStyle.plotBorder), lineWidth: px)
        }

        // 3. Reference values, dashed. One within 3 pt of the frame or a gridline would only thicken it, so it is left out.
        let occupied = [plot.minY, plot.maxY] + gridFractions.map(y) + (mirrored ? [zeroY] : [])
        var refs = Path()
        for value in references where value > scale.yMin && value < scale.yMax {
            let yy = pixels.crisp(geometry.y(value, in: plot, pixel: px))
            guard occupied.allSatisfy({ abs($0 - yy) >= 3 }) else { continue }
            refs.move(to: CGPoint(x: plot.minX, y: yy))
            refs.addLine(to: CGPoint(x: plot.maxX, y: yy))
        }
        context.stroke(refs, with: .color(ChartStyle.reference), style: StrokeStyle(lineWidth: px, dash: [2, 3]))

        // 4. Data, clipped to the plot so nothing reaches the gutter or the labels.
        var data = context
        data.clip(to: Path(plot))
        func dot(_ p: CGPoint, _ color: Color, _ weight: CGFloat) {
            // A sample with no neighbour (the first one, or one between gaps) has no line: show it as a dot.
            let d = weight + 1.5
            data.fill(Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)), with: .color(color))
        }
        if stacked {
            // Each band is filled only between its own top and the layer below, so its colour matches the legend.
            // Edges are stroked afterwards from the top layer down: where a layer has no thickness (0 W), the edge
            // of the layer below covers it instead of outlining the whole stack in the empty layer's colour.
            var below: [Int: CGFloat] = [:]
            var edges: [(Path, Color)] = []
            for index in series.indices {
                let s = series[index]
                var top: [Int: CGFloat] = [:]
                for points in segments(layers[index], plot: plot, pixel: px, peak: s.peak, geometry: geometry) where !points.isEmpty {
                    if points.count == 1 { dot(points[0], s.color, 1.25) }
                    var band = Path()
                    band.addLines(points)
                    for p in points.reversed() { band.addLine(to: CGPoint(x: p.x, y: below[Int(p.x)] ?? plot.maxY)) }
                    band.closeSubpath()
                    data.fill(band, with: .color(s.color.opacity(0.55)))
                    var line = Path()
                    line.addLines(points)
                    edges.append((line, s.color))
                    for p in points { top[Int(p.x)] = p.y }
                }
                below = top.merging(below) { new, _ in new }
            }
            for (line, color) in edges.reversed() {
                data.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
            }
        } else {
            for (index, s) in series.enumerated() {
                for points in segments(layers[index], plot: plot, pixel: px, peak: s.peak, geometry: geometry) where !points.isEmpty {
                    if points.count == 1 {
                        dot(points[0], s.color, s.weight)
                        continue
                    }
                    var line = Path()
                    line.addLines(points)
                    if s.fill && (scale.startsAtZero || mirrored) {
                        // Areas fill toward zero: the bottom edge, or the middle line of a mirrored lane.
                        var area = line
                        let base = mirrored ? zeroY : plot.maxY
                        area.addLine(to: CGPoint(x: points.last!.x, y: base))
                        area.addLine(to: CGPoint(x: points.first!.x, y: base))
                        area.closeSubpath()
                        data.fill(area, with: .color(s.color.opacity(mirrored ? 0.22 : 0.14)))
                    }
                    data.stroke(line, with: .color(s.color),
                                style: StrokeStyle(lineWidth: s.weight, lineCap: .round, lineJoin: .round, dash: s.dashed ? [3, 3] : []))
                }
            }
        }

        // 5. The frame on top.
        PlotChrome.border(&context, plot, pixels: pixels)

        // 6. Value axis: top, middle and bottom, each centred on its line. Zero is written "0", so a zero baseline and a
        //    fitted band (temperature) can be told apart now that every plot has the same frame.
        guard valueAxis else { return }
        let edges = LaneChart.edgeLabels(scale, kind: axisKind, mirrored: mirrored)
        let middle = mirrored ? "0" : Fmt.axis(abs(scale.mid), step: scale.step, kind: axisKind, top: abs(scale.yMax))
        let labels: [(String, Double)] = [(edges.top, 1), (middle, 0.5), (edges.bottom, 0)]
        for (string, f) in labels {
            PlotChrome.label(&context, string, y: pixels.crisp(y(f)), plot: plot, canvasWidth: size.width)
        }
    }
}

/// The hover rule and the dots on the sample under the pointer, inside the lane's plot rectangle. It is the only part
/// of a lane that redraws while the pointer moves.
private struct LaneHoverOverlay: View {
    let hover: HoverModel
    let times: [Double]
    let layers: [[Double]]
    let colors: [Color]
    let geometry: LaneGeometry
    let interval: Double
    let valueAxis: Bool
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let cursor = hover.cursor(start: geometry.start, end: geometry.end)
        Canvas { context, size in
            guard let cursor else { return }
            let pixels = PixelGrid(displayScale)
            let plot = LaneChart.plotRect(in: size, pixels: pixels, valueAxis: valueAxis)
            // The rule sits on the sample it reports, so rule, dots, headers and the time axis show one moment.
            let index = hoveredIndex(times, cursor: cursor, interval: interval)
            // A 1 pt rule centred on a half point is crisp at 1× and 2×.
            // The sample just before the window can be the nearest one at the left edge; the rule stays inside the plot.
            let hx = min(plot.maxX - 0.5, max(plot.minX + 0.5,
                                              geometry.x(index.map { times[$0] } ?? cursor, in: plot).rounded(.down) + 0.5))
            var rule = Path()
            rule.move(to: CGPoint(x: hx, y: plot.minY))
            rule.addLine(to: CGPoint(x: hx, y: plot.maxY))
            context.stroke(rule, with: .color(.primary.opacity(index == nil ? 0.2 : 0.45)), lineWidth: 1)
            guard let index else { return }
            for (k, values) in layers.enumerated() where values.indices.contains(index) && values[index].isFinite {
                let p = CGPoint(x: hx, y: geometry.y(values[index], in: plot, pixel: pixels.pixel))
                let dot = CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)
                // A ring in the page colour keeps the dot readable on a line or area of its own hue.
                context.fill(Path(ellipseIn: dot.insetBy(dx: -1.5, dy: -1.5)), with: .color(Color(nsColor: .textBackgroundColor)))
                context.fill(Path(ellipseIn: dot), with: .color(k < colors.count ? colors[k] : .primary))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Time labels under a single chart (the Sensors inspector): "지금" at the right edge, then the regular ticks, where the
/// plots draw their vertical gridlines. Labels never overlap; "지금" wins.
struct TimeAxis: View {
    let start: Double
    let end: Double

    /// Seconds before "지금" of the regular ticks, oldest last. Shared by the labels and the plots' gridlines.
    static func tickOffsets(window: Double) -> [Double] {
        let step = TimeAxis.step(for: window)
        var offsets: [Double] = []
        var offset = step
        while offset < window - step * 0.4 {
            offsets.append(offset)
            offset += step
        }
        return offsets
    }

    var body: some View {
        Canvas { context, size in
            let window = max(1, end - start)
            var placed: [(text: GraphicsContext.ResolvedText, rect: CGRect)] = []
            func add(_ string: String, at x: CGFloat) {
                let resolved = context.resolve(Text(string).font(.caption2).foregroundStyle(.secondary))
                let width = resolved.measure(in: size).width
                let cx = min(max(x, width / 2 + 2), size.width - width / 2 - 2)
                let rect = CGRect(x: cx - width / 2 - 4, y: 0, width: width + 8, height: size.height)
                guard !placed.contains(where: { $0.rect.intersects(rect) }) else { return }
                placed.append((resolved, rect))
            }
            add(String(localized: "지금"), at: size.width)
            for offset in TimeAxis.tickOffsets(window: window) {
                add(TimeAxis.label(offset), at: size.width * CGFloat(1 - offset / window))
            }
            for item in placed {
                context.draw(item.text, at: CGPoint(x: item.rect.midX, y: size.height / 2), anchor: .center)
            }
        }
        .frame(height: 16)
        .accessibilityHidden(true)
    }

    static func step(for window: Double) -> Double {
        switch window {
        case ...60: return 15
        case ...300: return 60
        case ...900: return 300
        case ...1800: return 600
        default: return 900
        }
    }

    static func label(_ seconds: Double) -> String {
        let s = Int(seconds)
        if s < 60 { return String(localized: "-\(s)초") }
        return s % 60 == 0 ? String(localized: "-\(s / 60)분") : String(localized: "-\(s / 60)분 \(s % 60)초")
    }
}

/// Minimal line graph for the popover rows, placed by time over a fixed window and a fixed physical range like the
/// charts: a short recording occupies only the recent part of the window instead of being stretched across it. One
/// hairline along the bottom shows the whole window.
struct Sparkline: View {
    let times: [Double]
    let values: [Double]
    let start: Double
    let end: Double
    var color: Color
    var range: ClosedRange<Double>
    var fill = true
    /// Samples further apart than this (sleep) are not joined.
    var gapLimit: Double = 10
    var lineWidth: CGFloat = 1
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Canvas { context, size in
            let pixels = PixelGrid(displayScale)
            let px = pixels.pixel
            let plot = CGRect(x: 0, y: 0, width: pixels.floor(size.width), height: pixels.floor(size.height))
            let window = max(1, end - start)
            // The range's limits fall on the centres of the bottom and top pixel rows, as in the charts.
            func y(_ v: Double) -> CGFloat {
                let f = (v - range.lowerBound) / max(1e-9, range.upperBound - range.lowerBound)
                return plot.maxY - px / 2 - CGFloat(min(1, max(0, f))) * (plot.height - px)
            }
            var base = Path()
            base.move(to: CGPoint(x: plot.minX, y: plot.maxY - px / 2))
            base.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY - px / 2))
            context.stroke(base, with: .color(ChartStyle.plotBorder), lineWidth: px)

            var segments: [[CGPoint]] = []
            var current: [CGPoint] = []
            var bucket: Int?
            var sum = 0.0, n = 0
            func flush() {
                if let b = bucket, n > 0 { current.append(CGPoint(x: CGFloat(b), y: y(sum / Double(n)))) }
                sum = 0
                n = 0
            }
            func breakLine() {
                flush()
                bucket = nil
                if !current.isEmpty { segments.append(current); current = [] }
            }
            var previous: Double?
            for i in 0..<min(times.count, values.count) {
                let v = values[i]
                if let previous, times[i] - previous > gapLimit { breakLine() }
                previous = times[i]
                guard v.isFinite else {
                    breakLine()
                    continue
                }
                let column = Int((plot.minX + CGFloat((times[i] - start) / window) * plot.width).rounded())
                if column != bucket {
                    flush()
                    bucket = column
                }
                sum += v
                n += 1
            }
            flush()
            if !current.isEmpty { segments.append(current) }

            var data = context
            data.clip(to: Path(plot))
            for points in segments {
                if points.count == 1 {
                    // A lone sample has no line to draw: show it as a dot.
                    let d = lineWidth + 1.5
                    data.fill(Path(ellipseIn: CGRect(x: points[0].x - d / 2, y: points[0].y - d / 2, width: d, height: d)),
                              with: .color(color))
                    continue
                }
                var line = Path()
                line.addLines(points)
                if fill {
                    var area = line
                    area.addLine(to: CGPoint(x: points.last!.x, y: plot.maxY))
                    area.addLine(to: CGPoint(x: points.first!.x, y: plot.maxY))
                    area.closeSubpath()
                    data.fill(area, with: .color(color.opacity(0.15)))
                }
                data.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Where a DVFS domain spent its active time: the five operating points that hold the most time, listed highest
/// clock first, with bars on a fixed 0–100 % scale. The rest are summed in one row, so the rows add up to the whole
/// and the block keeps the same height as states trade places.
struct FrequencyDistribution: View {
    /// Operating points in MHz, in the same order as `seconds`.
    let frequencies: [Double]
    /// Active time accumulated in each operating point.
    let seconds: [Double]
    var color: Color

    private struct Row: Identifiable {
        let id: Int
        let mhz: Double
        let share: Double
    }

    /// One format for every row: "<1%" for a share that would otherwise print as a misleading "0%".
    static func shareText(_ share: Double) -> String {
        share > 0 && share < 0.01 ? "<1%" : Fmt.percent(share)
    }

    var body: some View {
        let count = min(frequencies.count, seconds.count)
        let total = seconds.prefix(count).reduce(0, +)
        let rows = (0..<count)
            .filter { frequencies[$0] > 0 }
            .map { Row(id: $0, mhz: frequencies[$0], share: total > 0 ? seconds[$0] / total : 0) }
            .sorted { $0.mhz > $1.mhz }
        let ranked = rows.sorted { $0.share != $1.share ? $0.share > $1.share : $0.mhz > $1.mhz }
        let majorIDs = Set(ranked.prefix(5).map(\.id))
        let shown = rows.filter { majorIDs.contains($0.id) }
        // Every state not listed, used or not, so the rows add up to the cluster's number of states.
        let others = rows.filter { !majorIDs.contains($0.id) }
        let othersShare = others.reduce(0) { $0 + $1.share }
        if total <= 0 {
            Text("기록 없음")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
                ForEach(shown) { row in
                    GridRow {
                        Text(Fmt.frequency(row.mhz))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                            .gridColumnAlignment(.trailing)
                        MeterBar(fraction: row.share, color: color, height: 6)
                            .frame(minWidth: 48, maxWidth: 220)
                        Text(FrequencyDistribution.shareText(row.share))
                            .monospacedDigit()
                            .gridColumnAlignment(.trailing)
                    }
                }
                if !others.isEmpty {
                    GridRow {
                        Text("그 외 \(others.count)단계").foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        MeterBar(fraction: othersShare, color: Color(nsColor: .tertiaryLabelColor), height: 6)
                            .frame(minWidth: 48, maxWidth: 220)
                        Text(FrequencyDistribution.shareText(othersShare))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .font(.callout)
            .accessibilityElement(children: .combine)
        }
    }
}
