import SwiftUI

/// Summary shown when clicking the menu bar item: a quiet list in the manner of a menu bar extra.
struct PopoverView: View {
    @Environment(MonitorStore.self) private var store
    @Environment(AppActions.self) private var actions

    var body: some View {
        let s = store.snapshot
        let info = store.info
        let powerTop = max(10, store.sensorStats[MetricKey.powerSystem]?.max ?? 10)
        VStack(alignment: .leading, spacing: 0) {
            Text("\(info.modelName ?? info.modelIdentifier) · \(info.chipName) · 가동 \(Fmt.duration(s.cpu.uptime))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 8)

            Divider()
            group {
                PopoverRow(page: .cpu, title: "CPU", value: Fmt.percent(s.cpu.total.total),
                           detail: clocks(s.cpu, info.coreKinds),
                           key: MetricKey.cpuTotal, range: 0...100)
                PopoverRow(page: .gpu, title: "GPU", value: Fmt.percent(s.gpu.utilization),
                           detail: "\(Fmt.frequency(s.gpu.frequency?.mhz)) · \(Fmt.power(s.gpu.power))",
                           key: MetricKey.gpuUtil, range: 0...100)
                PopoverRow(page: .memory, title: String(localized: "메모리"), value: Fmt.bytes(s.memory.used),
                           detail: String(localized: "\(Fmt.bytes(s.memory.total, decimals: 0)) 중 · 압력 \(LevelColor.pressureTitle(s.memory.pressureLevel)) · 스왑 \(Fmt.bytes(s.memory.swapUsed))"),
                           key: MetricKey.memUsedPct, range: 0...100)
            }
            Divider()
            group {
                PopoverRow(page: .sensors, title: String(localized: "온도"), value: Fmt.temperature(s.cpu.temperatureAvg),
                           detail: String(localized: "CPU 평균 · 최고 \(Fmt.temperature(s.cpu.temperatureMax)) · GPU \(Fmt.temperature(s.gpu.temperatureAvg))"),
                           key: MetricKey.cpuTempAvg, range: 20...110)
                PopoverRow(page: .power, title: String(localized: "전력"), value: Fmt.power(s.power.systemTotal),
                           detail: String(localized: "시스템 · CPU \(Fmt.power(s.power.cpu)) · GPU \(Fmt.power(s.power.gpu))"),
                           key: MetricKey.powerSystem, range: 0...powerTop)
                if let fan = s.fans.first {
                    PopoverRow(page: .sensors, title: String(localized: "팬"), value: Fmt.rpm(fan.rpm),
                               detail: String(localized: "범위 \(Fmt.rpm(fan.minRPM)) – \(Fmt.rpm(fan.maxRPM))"),
                               key: MetricKey.fan(fan.id), range: 0...(fan.maxRPM ?? 6000))
                }
            }
            Divider()
            group {
                PopoverRow(page: .network, title: String(localized: "네트워크 수신"), value: Fmt.rate(s.network.rxRate),
                           detail: String(localized: "송신 \(Fmt.rate(s.network.txRate))"),
                           key: MetricKey.netRx, range: 0...max(64 * 1024, store.history.values(MetricKey.netRx, window: 60).filter(\.isFinite).max() ?? 0))
                PopoverRow(page: .network, title: String(localized: "디스크 읽기"), value: Fmt.rate(s.disk.readRate),
                           detail: String(localized: "쓰기 \(Fmt.rate(s.disk.writeRate))"),
                           key: MetricKey.diskRead, range: 0...max(1024 * 1024, store.history.values(MetricKey.diskRead, window: 60).filter(\.isFinite).max() ?? 0))
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("코어별 사용률").font(.callout.weight(.medium))
                    Spacer(minLength: 8)
                    CoreLegend(cores: s.cpu.cores, short: true).font(.caption)
                }
                CoreBars(groups: coreGroups(info.clusters, s.cpu.cores), plotHeight: 30, maxBar: 28)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            HStack {
                Button("CoreScope 열기") {
                    actions.closePopover()
                    actions.openMainWindow(nil)
                }
                .keyboardShortcut(.defaultAction)
                Spacer()
                Button {
                    actions.closePopover()
                    actions.openSettings(nil)
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("설정")
            }
            .controlSize(.regular)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(width: 340)
    }

    /// Clocks of the chip's two kinds of cores.
    private func clocks(_ cpu: CPUSample, _ kinds: [CoreKind]) -> String {
        func clock(_ kind: CoreKind) -> String { Fmt.frequency(cpu.clusters.first { $0.kind == kind }?.frequency?.mhz) }
        if kinds.contains(.superCore) {
            return kinds.contains(.performance)
                ? String(localized: "슈퍼 \(clock(.superCore)) · 성능 \(clock(.performance))")
                : String(localized: "슈퍼 \(clock(.superCore)) · 효율 \(clock(.efficiency))")
        }
        return String(localized: "성능 \(clock(.performance)) · 효율 \(clock(.efficiency))")
    }

    @ViewBuilder
    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
    }
}

struct PopoverRow: View {
    @Environment(MonitorStore.self) private var store
    @Environment(AppActions.self) private var actions
    let page: Page
    let title: String
    let value: String
    let detail: String
    let key: String
    let range: ClosedRange<Double>
    @State private var hovering = false

    var body: some View {
        Button {
            actions.closePopover()
            actions.openMainWindow(page)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.callout.weight(.medium))
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                }
                Spacer(minLength: 8)
                Text(value).font(.callout).monospacedDigit().lineLimit(1)
                // The last minute, placed by time (a fresh launch fills only the right end).
                let frame = HistoryFrame(store: store, window: 60)
                Sparkline(times: frame.times, values: store.history.values(key, window: 60), start: frame.start, end: frame.end,
                          color: .secondary, range: range, fill: false)
                    .frame(width: 52, height: 18)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(hovering ? Color(nsColor: .quaternaryLabelColor) : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(page.title) 보기")
    }
}
