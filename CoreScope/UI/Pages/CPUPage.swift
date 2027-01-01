import SwiftUI

/// Clusters in the order used everywhere: fastest kind first.
func orderedClusters(_ clusters: [ClusterTopology]) -> [ClusterTopology] {
    CoreKind.displayOrder.flatMap { kind in clusters.filter { $0.kind == kind } }
}

/// Cores grouped by cluster: clusters in `orderedClusters` order, cores by id. The CPU page, the overview and the
/// popover all use it, so cores appear in the same order everywhere. Cores outside every cluster come last.
func coreGroups(_ clusters: [ClusterTopology], _ cores: [CoreSample]) -> [[CoreSample]] {
    var remaining = Dictionary(cores.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var groups = orderedClusters(clusters).map { cluster in
        cluster.coreIDs.sorted().compactMap { remaining.removeValue(forKey: $0) }
    }
    groups.append(remaining.values.sorted { $0.id < $1.id })
    return groups.filter { !$0.isEmpty }
}

/// "성능 코어", or "성능 코어 2" on chips with several clusters of one kind, so legends can tell them apart.
func clusterName(_ cluster: ClusterTopology, in clusters: [ClusterTopology]) -> String {
    let siblings = clusters.filter { $0.kind == cluster.kind }
    guard siblings.count > 1, let index = siblings.firstIndex(where: { $0.id == cluster.id }) else { return clusterTitle(cluster.kind) }
    return "\(clusterTitle(cluster.kind)) \(index + 1)"
}

/// "성능", or "성능 2" with several clusters of one kind: legend names for narrow tiles. Three clusters and more leave
/// room only for letters: "S", "P1", "P2".
func clusterShortName(_ cluster: ClusterTopology, in clusters: [ClusterTopology]) -> String {
    let siblings = clusters.filter { $0.kind == cluster.kind }
    let letters = clusters.count > 2
    guard siblings.count > 1, let index = siblings.firstIndex(where: { $0.id == cluster.id }) else {
        return letters ? cluster.kind.letter : clusterShortTitle(cluster.kind)
    }
    return letters ? "\(cluster.kind.letter)\(index + 1)" : "\(clusterShortTitle(cluster.kind)) \(index + 1)"
}

func clusterShortTitle(_ kind: CoreKind) -> String {
    switch kind {
    case .superCore: return String(localized: "슈퍼")
    case .performance: return String(localized: "성능")
    case .efficiency: return String(localized: "효율")
    case .other: return String(localized: "코어")
    }
}

func clusterTitle(_ kind: CoreKind) -> String {
    switch kind {
    case .superCore: return String(localized: "슈퍼 코어")
    case .performance: return String(localized: "성능 코어")
    case .efficiency: return String(localized: "효율 코어")
    case .other: return String(localized: "코어")
    }
}

struct CPUPage: View {
    @Environment(MonitorStore.self) private var store

    var body: some View {
        let s = store.snapshot
        let clusters = orderedClusters(store.info.clusters)
        let average = s.cpu.loadAverage + [0, 0, 0]
        PageColumn {
            if !s.power.source.isAvailable {
                HelperNotice(message: String(localized: "권한 헬퍼 필요"))
            }

            // Each live value has one home: its tile header. Total usage leads the grid.
            HistoryGrid(lanes: lanes(clusters))

            FlowLayout {
                Stat(label: String(localized: "부하 평균"), value: String(format: "%.2f  %.2f  %.2f", average[0], average[1], average[2]),
                     template: "00.00  00.00  00.00")
                Stat(label: String(localized: "프로세스"), value: Fmt.count(s.cpu.processCount), template: "0,000")
                Stat(label: String(localized: "스레드"), value: Fmt.count(s.cpu.threadCount), template: "00,000")
            }

            CoreGrid(clusters: clusters)

            VStack(alignment: .leading, spacing: Space.group) {
                SectionHeader(String(localized: "클러스터"))
                ClusterComparison(topologies: clusters, samples: s.cpu.clusters)
            }

            TopProcessesSection(sort: .cpu)
        }
    }

    private func lanes(_ clusters: [ClusterTopology]) -> [LaneSpec] {
        let kinds = store.info.coreKinds.filter { $0 != .other }
        return [
            LaneSpec(id: "usage", title: String(localized: "CPU 사용률"), series: [
                SeriesSpec(key: MetricKey.cpuUser, name: String(localized: "사용자"), color: MetricColor.cpu.color, peak: true),
                SeriesSpec(key: MetricKey.cpuSystem, name: String(localized: "시스템"), color: MetricColor.cpuSystem.color, peak: true),
            ], stacked: true, yRange: 0...100, axis: .percent, value: { Fmt.percentValue($0) }),
            // Fixed range up to a round GHz above the fastest cluster; dashed hairlines mark each cluster's maximum.
            // Several clusters of one kind (Pro, Max, Ultra) are numbered, and the later ones are dashed.
            LaneSpec(id: "clock", title: String(localized: "클럭"), series: clusters.map { c in
                SeriesSpec(key: MetricKey.clusterFreq(c.id), name: clusterName(c, in: clusters), color: MetricColor.cluster(c.kind).color,
                           fill: false, dashed: clusters.first { $0.kind == c.kind }?.id != c.id, short: clusterShortName(c, in: clusters))
            }, yRange: 0...(ceil((clusters.compactMap(\.maxMHz).max() ?? 4000) / 1000) * 1000), axis: .frequency,
                     value: { Fmt.frequency($0) }, references: clusters.compactMap(\.maxMHz)),
            // The average sensor of each kind of core and the hottest CPU sensor.
            LaneSpec(id: "temp", title: String(localized: "온도"), series: kinds.map {
                SeriesSpec(key: MetricKey.kindTemp($0), name: clusterTitle($0), color: MetricColor.cluster($0).color,
                           fill: false, short: clusterShortTitle($0))
            } + [SeriesSpec(key: MetricKey.cpuTempMax, name: String(localized: "최고"), color: MetricColor.total.color, fill: false, dashed: true, peak: true)],
                     fitted: true, axis: .temperature, value: { Fmt.temperature($0) }),
            // The CPU total is a neutral area; the clusters' lines are drawn over it while they are recorded.
            LaneSpec(id: "power", title: String(localized: "전력"),
                     series: [SeriesSpec(key: MetricKey.cpuPower, name: String(localized: "CPU 전체"), color: MetricColor.total.color, peak: true)]
                        + clusters.filter { $0.energyChannel != nil }.map { c in
                            SeriesSpec(key: MetricKey.clusterPower(c.id), name: clusterName(c, in: clusters), color: MetricColor.cluster(c.kind).color,
                                       fill: false, dashed: clusters.first { $0.kind == c.kind }?.id != c.id, short: clusterShortName(c, in: clusters))
                        },
                     minYMax: 2, axis: .power, value: { Fmt.power($0) },
                     headlineKey: MetricKey.cpuPower),
        ]
    }
}

/// The CPU's clusters side by side: one column per cluster, the same rows in the same order.
struct ClusterComparison: View {
    @Environment(MonitorStore.self) private var store
    let topologies: [ClusterTopology]
    let samples: [ClusterSample]

    private struct Column: Identifiable {
        var id: String { topology.id }
        let topology: ClusterTopology
        let sample: ClusterSample
    }

    private struct Row: Identifiable {
        var id: String { label }
        let label: String
        let value: (ClusterTopology, ClusterSample) -> String
    }

    /// Only what the charts above don't already show; clock, temperature and power live in their tiles.
    private static let rows: [Row] = [
        Row(label: String(localized: "사용률")) { _, c in Fmt.percent(c.usage) },
        Row(label: String(localized: "활성 비율")) { _, c in Fmt.percent(c.frequency?.activeResidency) },
        Row(label: String(localized: "클럭 범위")) { t, _ in "\(Fmt.frequency(t.minMHz)) – \(Fmt.frequency(t.maxMHz))" },
        Row(label: String(localized: "클럭 단계")) { t, _ in String(localized: "\(t.frequenciesMHz.filter { $0 > 0 }.count)단계") },
        Row(label: String(localized: "L2 캐시")) { t, _ in t.l2Bytes.map { Fmt.bytes(UInt64($0), decimals: 0) } ?? Fmt.dash },
    ]

    /// The widest row label in the current language, at least 72 pt.
    private static let labelWidth: CGFloat = {
        let font = NSFont.preferredFont(forTextStyle: .body)
        let labels = rows.map(\.label) + [String(localized: "클럭 분포")]
        let widest = labels.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return max(72, widest.rounded(.up) + 2)
    }()
    private static let spacing: CGFloat = 24

    var body: some View {
        let columns = topologies.compactMap { t in samples.first { $0.id == t.id }.map { Column(topology: t, sample: $0) } }
        // Fixed column widths that fill the page column; chips with more clusters continue in further blocks of three.
        let perBlock = max(1, min(3, columns.count))
        let width = ((Space.pageWidth - ClusterComparison.labelWidth - CGFloat(perBlock) * ClusterComparison.spacing)
                     / CGFloat(perBlock)).rounded(.down)
        VStack(alignment: .leading, spacing: Space.section) {
            ForEach(Array(stride(from: 0, to: columns.count, by: perBlock)), id: \.self) { first in
                block(Array(columns[first..<min(columns.count, first + perBlock)]), width: width)
            }
        }
        .font(.body)
    }

    private func block(_ columns: [Column], width: CGFloat) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: ClusterComparison.spacing, verticalSpacing: 7) {
            GridRow {
                Color.clear.frame(width: ClusterComparison.labelWidth, height: 1)
                ForEach(columns) { column in
                    ClusterHeading(cluster: column.topology, clusters: topologies)
                        .frame(width: width, alignment: .leading)
                }
            }
            ForEach(ClusterComparison.rows) { row in
                GridRow {
                    Text(row.label)
                        .foregroundStyle(.secondary)
                    ForEach(columns) { column in
                        Text(row.value(column.topology, column.sample))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
            }
            GridRow(alignment: .top) {
                Text("클럭 분포")
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                ForEach(columns) { column in
                    FrequencyDistribution(frequencies: column.topology.frequenciesMHz,
                                          seconds: store.residency[column.topology.id] ?? [],
                                          color: MetricColor.cluster(column.topology.kind).color)
                        .frame(width: width, alignment: .leading)
                        .padding(.top, 6)
                }
            }
        }
    }
}

/// One small history chart per core, in the manner of Task Manager's logical-processor view. Each cluster is a block of
/// tiles and every block has the same number of rows, so the blocks stand side by side as one rectangle: 4 + 6 cores
/// make 2 × 2 and 3 × 2, 12 + 4 make 3 × 4 and 1 × 4. Tiles come from the topology, so the grid has its final shape
/// before the first sample arrives. The tiles share one hover position, like the chart grid.
struct CoreGrid: View {
    @Environment(MonitorStore.self) private var store
    @Environment(AppSettings.self) private var settings
    /// In display order (`orderedClusters`).
    let clusters: [ClusterTopology]
    @State private var hover = HoverModel()

    static let spacing: CGFloat = 8
    static let rowSpacing: CGFloat = 10
    static let blockSpacing: CGFloat = 24
    /// Narrower tiles could no longer hold "코어 10" and "100%" side by side.
    static let maxColumns = 7

    private struct Block: Identifiable {
        var id: String { cluster?.id ?? "rest" }
        let cluster: ClusterTopology?
        let coreIDs: [Int]
    }

    /// The fewest rows that keep the grid within `maxColumns` with the fewest empty places.
    static func rowCount(_ counts: [Int]) -> Int {
        let total = counts.reduce(0, +)
        guard total > 0 else { return 1 }
        var best = (rows: total, empty: Int.max)
        for rows in 1...total {
            let columns = counts.reduce(0) { $0 + ($1 + rows - 1) / rows }
            guard columns <= maxColumns else { continue }
            let empty = counts.reduce(0) { $0 + ($1 + rows - 1) / rows * rows - $1 }
            if empty < best.empty { best = (rows, empty) }
        }
        return best.rows
    }

    var body: some View {
        let _ = store.tick
        let frame = HistoryFrame(store: store, window: settings.chartWindow)
        let blocks = makeBlocks()
        let rows = CoreGrid.rowCount(blocks.map(\.coreIDs.count))
        let columns = blocks.map { ($0.coreIDs.count + rows - 1) / rows }
        let totalColumns = max(1, columns.reduce(0, +))
        let gaps = CGFloat(totalColumns - blocks.count) * CoreGrid.spacing + CGFloat(max(0, blocks.count - 1)) * CoreGrid.blockSpacing
        let tileWidth = ((Space.pageWidth - gaps) / CGFloat(totalColumns)).rounded(.down)
        let plotHeight = min(64, max(44, (tileWidth * 0.42).rounded()))
        // Only Apple silicon reports a clock per core (IOReport); elsewhere it would be all dashes.
        let showsClock = store.info.isAppleSilicon
        VStack(alignment: .leading, spacing: Space.group) {
            SectionHeader(title: String(localized: "코어별 사용률")) {
                ChartMoment(frame: frame, hover: hover)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: CoreGrid.blockSpacing) {
                ForEach(blocks.indices, id: \.self) { b in
                    let block = blocks[b], blockColumns = columns[b]
                    VStack(alignment: .leading, spacing: 8) {
                        if blocks.count > 1, let cluster = block.cluster {
                            ClusterHeading(cluster: cluster, clusters: clusters)
                        }
                        VStack(alignment: .leading, spacing: CoreGrid.rowSpacing) {
                            ForEach(0..<rows, id: \.self) { row in
                                HStack(alignment: .top, spacing: CoreGrid.spacing) {
                                    ForEach(block.coreIDs.dropFirst(row * blockColumns).prefix(blockColumns), id: \.self) { id in
                                        CoreTile(id: id, kind: block.cluster?.kind ?? .other, frame: frame, hover: hover,
                                                 plotHeight: plotHeight, showsClock: showsClock)
                                            .frame(width: tileWidth)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Cluster blocks from the topology; cores outside every cluster (none on Apple silicon) form a last block.
    private func makeBlocks() -> [Block] {
        var blocks = clusters.map { Block(cluster: $0, coreIDs: $0.coreIDs.sorted()) }.filter { !$0.coreIDs.isEmpty }
        let listed = Set(blocks.flatMap(\.coreIDs))
        let rest = store.snapshot.cpu.cores.map(\.id).filter { !listed.contains($0) }.sorted()
        if !rest.isEmpty { blocks.append(Block(cluster: nil, coreIDs: rest)) }
        return blocks
    }
}

/// "코어 6  2.98 GHz        22%" above the core's 0–100 % history. The figures follow the pointer like the chart headers.
private struct CoreTile: View {
    @Environment(MonitorStore.self) private var store
    let id: Int
    let kind: CoreKind
    let frame: HistoryFrame
    let hover: HoverModel
    let plotHeight: CGFloat
    let showsClock: Bool

    var body: some View {
        let usage = store.history.values(MetricKey.core(id), window: frame.window)
        let clock = showsClock ? store.history.values(MetricKey.coreFreq(id), window: frame.window) : []
        VStack(alignment: .leading, spacing: 3) {
            CoreTileLabel(id: id, usage: usage, clock: clock, showsClock: showsClock, frame: frame, hover: hover)
            LaneChart(times: frame.times,
                      series: [ChartSeries(id: MetricKey.core(id), name: String(localized: "코어 \(id)"), color: MetricColor.cluster(kind).color,
                                           values: usage, peak: true)],
                      start: frame.start, end: frame.end, scale: LaneScale(yMin: 0, yMax: 100), axisKind: .percent,
                      gapLimit: frame.gapLimit, interval: frame.interval, hover: hover,
                      accessibilityText: { Fmt.percentValue($0) }, valueAxis: false)
                .frame(height: plotHeight)
        }
    }
}

private struct CoreTileLabel: View {
    let id: Int
    let usage: [Double]
    let clock: [Double]
    let showsClock: Bool
    let frame: HistoryFrame
    let hover: HoverModel

    var body: some View {
        let cursor = hover.cursor(start: frame.start, end: frame.end)
        let index = cursor != nil ? hoveredIndex(frame.times, cursor: cursor, interval: frame.interval)
                                  : (frame.times.isEmpty ? nil : frame.times.count - 1)
        // An idle core reports 0 MHz: shown as "–" like the gaps in the clock chart.
        let mhz = value(clock, index).flatMap { $0 > 0 ? $0 : nil }
        ViewThatFits(in: .horizontal) {
            row(usage: value(usage, index), mhz: mhz, showsClock: showsClock)
            row(usage: value(usage, index), mhz: nil, showsClock: false)
        }
        .font(.callout)
        .monospacedDigit()
        .lineLimit(1)
    }

    private func row(usage: Double?, mhz: Double?, showsClock: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("코어 \(id)").foregroundStyle(.secondary)
                if showsClock {
                    ReservedText(Fmt.frequency(mhz), template: "0.00 GHz", alignment: .leading)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            ReservedText(Fmt.percentValue(usage), template: "100%")
        }
    }

    private func value(_ values: [Double], _ index: Int?) -> Double? {
        guard let index, values.indices.contains(index), values[index].isFinite else { return nil }
        return values[index]
    }
}

/// "● 성능 코어 (4개)", the same heading over the cluster table's columns and the per-core rows; numbered like the chart
/// legends on chips with several clusters of one kind. Always one line, so that blocks side by side stay level: where
/// the full name does not fit, the short one stands in.
private struct ClusterHeading: View {
    let cluster: ClusterTopology
    let clusters: [ClusterTopology]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(clusterName(cluster, in: clusters))
            row(clusterShortName(cluster, in: clusters))
        }
        .lineLimit(1)
    }

    private func row(_ name: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(MetricColor.cluster(cluster.kind).color).frame(width: 8, height: 8)
            Text(name).font(.headline)
            Text("(\(cluster.coreIDs.count)개)").foregroundStyle(.secondary)
        }
    }
}
