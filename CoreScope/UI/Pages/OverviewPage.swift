import SwiftUI

/// One tile per component, in pairs: CPU beside its cores, GPU beside memory, temperature beside power, network beside
/// disk. Each header carries the component's live values (plotted ones as the legend, related ones as notes) and
/// opens the component's page.
struct OverviewPage: View {
    @Environment(MonitorStore.self) private var store

    var body: some View {
        let s = store.snapshot
        let lanes = lanes(s)
        let groups = coreGroups(store.info.clusters, s.cpu.cores)
        PageColumn {
            HistoryGrid(tiles: [.lane(lanes[0]), .custom(id: "cores") { AnyView(CoreLoadTile(groups: groups, plotHeight: $0)) }]
                        + lanes.dropFirst().map { .lane($0) })
        }
    }

    private func lanes(_ s: Snapshot) -> [LaneSpec] {
        let p = s.cpu.clusters.first { $0.kind == .performance }
        let e = s.cpu.clusters.first { $0.kind == .efficiency }
        var thermal = [LaneNote(label: String(localized: "CPU 최고"), value: Fmt.temperature(s.cpu.temperatureMax), template: "100°C")]
        if let fan = s.fans.first {
            thermal.append(LaneNote(label: String(localized: "팬"), value: Fmt.rpm(fan.rpm), template: "0,000 RPM"))
        }
        if s.thermalPressure != .nominal && s.thermalPressure != .unknown {
            thermal.append(LaneNote(label: String(localized: "열 압력"), value: s.thermalPressure.title, tint: .orange))
        }
        // The used amount is never wider than the installed amount, so the note reserves just that width.
        let usedTemplate = Fmt.bytes(s.memory.total, fixed: true).replacingOccurrences(of: "[0-9]", with: "0", options: .regularExpression)
        // Every title opens its page.
        return [
            LaneSpec(id: "cpu", title: "CPU", series: [
                SeriesSpec(key: MetricKey.cpuUser, name: String(localized: "사용자"), color: MetricColor.cpu.color, peak: true),
                SeriesSpec(key: MetricKey.cpuSystem, name: String(localized: "시스템"), color: MetricColor.cpuSystem.color, peak: true),
            ], stacked: true, yRange: 0...100, axis: .percent, value: { Fmt.percentValue($0) }, destination: .cpu,
                     notes: [LaneNote(label: String(localized: "성능 코어"), value: Fmt.frequency(p?.frequency?.mhz), template: "0.00 GHz"),
                             LaneNote(label: String(localized: "효율 코어"), value: Fmt.frequency(e?.frequency?.mhz), template: "0.00 GHz")]),
            LaneSpec(id: "gpu", title: "GPU", series: [
                SeriesSpec(key: MetricKey.gpuUtil, name: String(localized: "장치"), color: MetricColor.gpu.color, peak: true),
            ], yRange: 0...100, axis: .percent, value: { Fmt.percentValue($0) }, destination: .gpu,
                     notes: [LaneNote(label: String(localized: "클럭"), value: Fmt.frequencyMHz(s.gpu.frequency?.mhz), template: "0,000 MHz")]),
            LaneSpec(id: "mem", title: String(localized: "메모리"), series: [
                SeriesSpec(key: MetricKey.memUsedPct, name: String(localized: "사용"), color: MetricColor.memoryApp.color),
            ], yRange: 0...100, axis: .percent, value: { Fmt.percentValue($0) }, destination: .memory,
                     notes: [LaneNote(label: String(localized: "사용 중"), value: "\(Fmt.bytes(s.memory.used, fixed: true)) / \(Fmt.bytes(s.memory.total, decimals: 0))",
                                      template: "\(usedTemplate) / \(Fmt.bytes(s.memory.total, decimals: 0))"),
                             LaneNote(label: String(localized: "압력"), value: LevelColor.pressureTitle(s.memory.pressureLevel),
                                      tint: s.memory.pressureLevel >= 2 ? LevelColor.pressure(s.memory.pressureLevel) : nil),
                             LaneNote(label: String(localized: "스왑"), value: Fmt.bytes(s.memory.swapUsed, fixed: true), template: "000.0 MB")]),
            LaneSpec(id: "temp", title: String(localized: "온도"), series: [
                SeriesSpec(key: MetricKey.gpuTempAvg, name: "GPU", color: MetricColor.gpu.color, fill: false, weight: 1),
                SeriesSpec(key: MetricKey.cpuTempAvg, name: "CPU", color: MetricColor.cpu.color, fill: false),
            ], fitted: true, axis: .temperature, value: { Fmt.temperature($0) }, destination: .sensors, notes: thermal),
            // Whole-Mac power (SMC) only: the SoC's own figures are a different measurement scope, so they are notes.
            LaneSpec(id: "power", title: String(localized: "전력"), series: [
                SeriesSpec(key: MetricKey.powerSystem, name: String(localized: "시스템 전체"), color: MetricColor.total.color, peak: true),
            ], minYMax: 5, axis: .power, value: { Fmt.watts($0, decimals: 1) }, destination: .power,
                     notes: [LaneNote(label: "CPU", value: Fmt.power(s.power.cpu), template: "00.00 W"),
                             LaneNote(label: "GPU", value: Fmt.power(s.power.gpu), template: "00.00 W")]),
            LaneSpec(id: "net", title: String(localized: "네트워크"), series: [
                SeriesSpec(key: MetricKey.netRx, name: String(localized: "수신"), color: MetricColor.received.color, peak: true),
                SeriesSpec(key: MetricKey.netTx, name: String(localized: "송신"), color: MetricColor.sent.color, peak: true),
            ], minYMax: 64 * 1024, binary: true, axis: .rate, value: { Fmt.rate($0) }, destination: .network,
                     mirrored: true),
            LaneSpec(id: "disk", title: String(localized: "디스크"), series: [
                SeriesSpec(key: MetricKey.diskRead, name: String(localized: "읽기"), color: MetricColor.received.color, peak: true),
                SeriesSpec(key: MetricKey.diskWrite, name: String(localized: "쓰기"), color: MetricColor.sent.color, peak: true),
            ], minYMax: 1024 * 1024, binary: true, axis: .rate, value: { Fmt.rate($0) }, destination: .network,
                     mirrored: true),
        ]
    }
}

/// Current load per core as a tile: title (opens the CPU page) and the cluster legend in the header rows, the bars in
/// the plot, and the core numbers in the footer row where the other tiles write their time span.
private struct CoreLoadTile: View {
    let groups: [[CoreSample]]
    let plotHeight: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: TileText.rowSpacing) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    LineStrut(font: .title2)
                    TileTitle(title: String(localized: "코어별 사용률"), destination: .cpu)
                    Spacer(minLength: 0)
                }
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    LineStrut(font: .callout)
                    CoreLegend(cores: Array(groups.joined()))
                        .font(.callout)
                    Spacer(minLength: 12)
                    EdgeLabel(text: "100%")
                }
            }
            CoreBars(groups: groups, plotHeight: plotHeight, numbersGap: TileText.footerGap, numbersHeight: TileText.footerHeight)
                .padding(.top, TileText.plotGap)
        }
    }
}
