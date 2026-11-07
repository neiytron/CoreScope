import SwiftUI

struct GPUPage: View {
    @Environment(MonitorStore.self) private var store

    var body: some View {
        let s = store.snapshot
        let info = store.info
        // The first operating point of the GPU table is "off"; the residency fractions start after it.
        let table = info.gpuFrequenciesMHz.first == 0 ? Array(info.gpuFrequenciesMHz.dropFirst()) : info.gpuFrequenciesMHz
        PageColumn {
            // Usage takes the grid's first, whole row with the page's one large number, in the GPU's hue; renderer and
            // tiler are thin neutral lines drawn under it. The supporting charts are neutral, two to a row.
            HistoryGrid(lanes: [
                LaneSpec(id: "util", title: String(localized: "장치 사용률"), series: [
                    SeriesSpec(key: MetricKey.gpuRenderer, name: String(localized: "렌더러"), color: MetricColor.neutral.color, fill: false, peak: true, weight: 1),
                    SeriesSpec(key: MetricKey.gpuTiler, name: String(localized: "타일러"), color: MetricColor.neutral.color, fill: false, dashed: true, peak: true, weight: 1),
                    SeriesSpec(key: MetricKey.gpuUtil, name: String(localized: "장치"), color: MetricColor.gpu.color, peak: true),
                ], yRange: 0...100, axis: .percent, value: { Fmt.percentValue($0) },
                         notes: [LaneNote(label: String(localized: "활성 비율"), value: Fmt.percent(s.gpu.frequency?.activeResidency), template: "100%")],
                         headlineKey: MetricKey.gpuUtil),
                LaneSpec(id: "clock", title: String(localized: "클럭"), series: [
                    SeriesSpec(key: MetricKey.gpuFreq, name: "GPU", color: MetricColor.neutral.color, fill: false),
                ], yRange: 0...(ceil((table.max() ?? 1500) / 400) * 400), axis: .frequencyMHz,
                         value: { Fmt.frequencyMHz($0) }, references: table.max().map { [$0] } ?? []),
                LaneSpec(id: "temp", title: String(localized: "온도"), series: [
                    SeriesSpec(key: MetricKey.gpuTempAvg, name: String(localized: "평균"), color: MetricColor.neutral.color, fill: false),
                    SeriesSpec(key: MetricKey.gpuTempMax, name: String(localized: "최고"), color: MetricColor.total.color, fill: false, dashed: true, peak: true),
                ], fitted: true, axis: .temperature, value: { Fmt.temperature($0) }),
                LaneSpec(id: "power", title: String(localized: "전력"), series: [
                    SeriesSpec(key: MetricKey.gpuPower, name: "GPU", color: MetricColor.neutral.color, peak: true),
                ], minYMax: 1, axis: .power, value: { Fmt.power($0) }),
                LaneSpec(id: "mem", title: String(localized: "메모리"), series: [
                    SeriesSpec(key: MetricKey.gpuMemory, name: String(localized: "사용 중"), color: MetricColor.neutral.color),
                ], minYMax: 512 * 1024 * 1024, binary: true, axis: .bytes, value: { Fmt.bytes($0, fixed: true) },
                         notes: [LaneNote(label: String(localized: "할당"), value: Fmt.bytes(s.gpu.memoryAllocated, fixed: true), template: "00.0 GB")]),
            ])

            // The grid's two columns: the clock distribution and the GPU's facts.
            HStack(alignment: .top, spacing: HistoryGrid.spacing) {
                VStack(alignment: .leading, spacing: Space.group) {
                    SectionHeader(String(localized: "클럭 분포"))
                    if table.isEmpty {
                        Text(Fmt.dash).font(.callout).foregroundStyle(.secondary)
                    } else {
                        FrequencyDistribution(frequencies: table, seconds: store.residency["gpu"] ?? [],
                                              color: MetricColor.gpu.color)
                    }
                }
                .frame(width: HistoryGrid.cellWidth, alignment: .leading)
                VStack(alignment: .leading, spacing: Space.group) {
                    SectionHeader(String(localized: "GPU 정보"))
                    PropertyList(items: gpuInfo(info, table: table))
                }
                .frame(width: HistoryGrid.cellWidth, alignment: .leading)
            }
        }
    }

    private func gpuInfo(_ info: StaticSystemInfo, table: [Double]) -> [PropertyList.Item] {
        var items = [
            PropertyList.Item(String(localized: "모델"), info.gpuName ?? Fmt.dash),
            PropertyList.Item(String(localized: "GPU 코어"), info.gpuCoreCount.map { String(localized: "\($0)개") } ?? Fmt.dash),
            PropertyList.Item(String(localized: "클럭 범위"), table.isEmpty ? Fmt.dash
                              : "\(Fmt.frequency(table.filter { $0 > 0 }.min())) – \(Fmt.frequency(table.max())) · \(String(localized: "\(table.count)단계"))"),
        ]
        if let metal = info.metal {
            items += [
                PropertyList.Item(String(localized: "Metal 지원"), metal.families.joined(separator: ", ")),
                PropertyList.Item(String(localized: "통합 메모리"), metal.hasUnifiedMemory ? String(localized: "예") : String(localized: "아니요")),
                PropertyList.Item(String(localized: "권장 작업 세트"), Fmt.bytes(metal.recommendedWorkingSet)),
                PropertyList.Item(String(localized: "하드웨어 레이 트레이싱"), metal.supportsRaytracing ? String(localized: "지원") : String(localized: "지원 안 함")),
            ]
        }
        return items
    }
}

struct MemoryPage: View {
    @Environment(MonitorStore.self) private var store

    var body: some View {
        let s = store.snapshot
        let m = s.memory
        let segments = [
            StackedSegment(label: String(localized: "앱 메모리"), value: Double(m.app), color: MetricColor.memoryApp.color),
            StackedSegment(label: String(localized: "와이어드 메모리"), value: Double(m.wired), color: MetricColor.memoryWired.color),
            StackedSegment(label: String(localized: "압축됨"), value: Double(m.compressed), color: MetricColor.memoryCompressed.color),
            StackedSegment(label: String(localized: "캐시된 파일"), value: Double(m.cached), color: MetricColor.memoryCached.color),
        ]
        PageColumn {
            VStack(alignment: .leading, spacing: 16) {
                FlowLayout {
                    Stat(label: String(localized: "사용 중"), value: Fmt.bytes(m.used, fixed: true),
                         detail: String(localized: "전체 \(Fmt.bytes(m.total, decimals: 0)) 중 \(Fmt.percent(m.usedFraction))"),
                         emphasis: .prominent, template: "00.0 GB")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("메모리 압력").font(.subheadline).foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Circle().fill(LevelColor.pressure(m.pressureLevel)).frame(width: 9, height: 9)
                            Text(LevelColor.pressureTitle(m.pressureLevel)).font(.title3)
                        }
                    }
                    Stat(label: String(localized: "스왑 사용"), value: Fmt.bytes(m.swapUsed, fixed: true),
                         detail: m.swapTotal > 0 ? String(localized: "할당 \(Fmt.bytes(m.swapTotal, fixed: true))") : String(localized: "스왑 파일 없음"), template: "000.0 MB")
                }
                StackedBar(segments: segments, total: Double(m.total))
                FlowLayout(spacing: 24, lineSpacing: 6) {
                    ForEach(segments) { segment in
                        LegendItem(color: segment.color, label: segment.label, value: Fmt.bytes(UInt64(segment.value), fixed: true))
                    }
                    LegendItem(color: Color(nsColor: .quaternaryLabelColor), label: String(localized: "여유"), value: Fmt.bytes(m.free, fixed: true))
                }
            }

            VStack(alignment: .leading, spacing: Space.group) {
                SectionHeader(String(localized: "페이징"), detail: String(localized: "초당"))
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 28, verticalSpacing: 5) {
                    ForEach(pagingRows(m), id: \.label) { row in
                        GridRow {
                            Text(row.label).foregroundStyle(.secondary)
                            // Sub-label and value in separate cells, so the numbers line up in columns.
                            Text(row.values[0].0).foregroundStyle(.secondary)
                            ReservedText(Fmt.count(Int(row.values[0].1)), template: "00,000").monospacedDigit()
                            Text(row.values[1].0).foregroundStyle(.secondary)
                            ReservedText(Fmt.count(Int(row.values[1].1)), template: "00,000").monospacedDigit()
                        }
                    }
                }
                .font(.callout)
            }

            HistoryGrid(lanes: [
                LaneSpec(id: "composition", title: String(localized: "메모리 구성"), series: [
                    SeriesSpec(key: MetricKey.memApp, name: String(localized: "앱"), color: MetricColor.memoryApp.color),
                    SeriesSpec(key: MetricKey.memWired, name: String(localized: "와이어드"), color: MetricColor.memoryWired.color),
                    SeriesSpec(key: MetricKey.memCompressed, name: String(localized: "압축됨"), color: MetricColor.memoryCompressed.color),
                ], stacked: true, yRange: 0...Double(max(1, m.total)), binary: true, axis: .bytes,
                         value: { Fmt.bytes($0, fixed: true) }),
                LaneSpec(id: "pressure", title: String(localized: "메모리 압력"), series: [
                    SeriesSpec(key: MetricKey.memPressurePct, name: String(localized: "압력"), color: MetricColor.neutral.color, fill: false),
                ], yRange: 0...100, axis: .percent, value: { Fmt.percentValue($0) }),
                LaneSpec(id: "swap", title: String(localized: "스왑"), series: [
                    SeriesSpec(key: MetricKey.swapUsed, name: String(localized: "사용"), color: MetricColor.neutral.color),
                ], minYMax: 1024 * 1024 * 1024, binary: true, axis: .bytes, value: { Fmt.bytes($0, fixed: true) }),
            ])

            TopProcessesSection(sort: .memory, limit: 10, showsNotice: true)
        }
    }

    private func pagingRows(_ m: MemorySample) -> [(label: String, values: [(String, Double)])] {
        [
            (String(localized: "페이지"), [(String(localized: "인"), m.pageInsPerSec), (String(localized: "아웃"), m.pageOutsPerSec)]),
            (String(localized: "스왑"), [(String(localized: "인"), m.swapInsPerSec), (String(localized: "아웃"), m.swapOutsPerSec)]),
            (String(localized: "압축기"), [(String(localized: "압축"), m.compressionsPerSec), (String(localized: "해제"), m.decompressionsPerSec)]),
        ]
    }
}

struct LegendItem: View {
    let color: Color
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9)
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
        .font(.callout)
        .fixedSize()
    }
}
