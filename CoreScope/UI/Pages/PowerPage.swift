import SwiftUI

struct PowerPage: View {
    @Environment(MonitorStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(AppNavigation.self) private var navigation
    /// SoC channels listed under the details, by name: kept while a sample lacks the Energy Model read, so the list
    /// does not vanish and return; such a sample shows "–" in it.
    @State private var componentNames: [String] = []

    var body: some View {
        let s = store.snapshot
        let p = s.power
        // Every SMC power key in a fixed order (board inputs first, then by key), so rows never trade places.
        let inputs = ["PSTR", "PDTR", "PD0R", "PPBR"]
        let rails = s.sensors
            .filter { $0.source == .smc && $0.kind == .power }
            .sorted { a, b in
                let ia = inputs.firstIndex(of: a.key) ?? inputs.count, ib = inputs.firstIndex(of: b.key) ?? inputs.count
                return ia != ib ? ia < ib : a.key < b.key
            }
        PageColumn {
            // Whole computer (SMC) first, then what the SoC itself draws (energy counters): different scopes,
            // so the two are never added or subtracted.
            FlowLayout {
                Stat(label: String(localized: "시스템 전체"), value: Fmt.watts(p.systemTotal, decimals: 1), emphasis: .prominent, template: "000.0 W")
                if let battery = p.battery {
                    Stat(label: String(localized: "배터리"), value: Fmt.watts(battery, decimals: 1), template: "00.0 W")
                }
            }

            VStack(alignment: .leading, spacing: Space.group) {
                SectionHeader(String(localized: "SoC 구성 요소"))
                SoCBreakdown(power: p, kinds: store.info.coreKinds.filter { $0 != .other })
                if !p.source.isAvailable {
                    HelperNotice(message: String(localized: "권한 헬퍼 필요"))
                }
            }

            HistoryGrid(lanes: lanes)

            let detailed = p.components.filter { $0.watts > 0.0005 }
            if !componentNames.isEmpty {
                VStack(alignment: .leading, spacing: Space.group) {
                    SectionHeader(String(localized: "SoC 세부 항목"))
                    ComponentList(names: componentNames, components: detailed)
                }
            }

            VStack(alignment: .leading, spacing: Space.group) {
                SectionHeader(title: String(localized: "전력 센서"), detail: String(localized: "\(rails.count)개")) {
                    Button("센서에서 보기") {
                        navigation.sensors.search = "SMC P"
                        navigation.page = .sensors
                    }
                    .buttonStyle(.link)
                    .font(.callout)
                }
                RailList(rails: rails)
            }

            if let battery = s.battery {
                BatterySection(battery: battery)
            }
        }
        .onChange(of: componentSignature(store.snapshot.power), initial: true) { _, names in
            if !names.isEmpty { componentNames = names }
        }
        .onAppear { store.detailConsumers += 1 }
        .onDisappear { store.detailConsumers -= 1 }
    }

    /// Channel names of a sample that has the SoC detail channels, highest first; empty for one that has not.
    private func componentSignature(_ p: PowerSample) -> [String] {
        let detailed = p.components.filter { $0.watts > 0.0005 }
        guard detailed.contains(where: { !SoCBreakdown.summarized.contains($0.name) }) else { return [] }
        return detailed.map(\.name)
    }

    private var lanes: [LaneSpec] {
        // Charts for what was recorded in the window shown, so a source that stopped (DRAM before the helper took
        // over, say) does not leave an empty chart behind.
        let window = settings.chartWindow
        let cpuRecorded = store.history.hasValues(MetricKey.cpuPower, window: window)
        var lanes = [
            LaneSpec(id: "system", title: String(localized: "시스템"), series: [
                SeriesSpec(key: MetricKey.powerDCIn, name: String(localized: "DC 입력"), color: MetricColor.neutral.color, fill: false, dashed: true,
                           peak: true, weight: 1),
                SeriesSpec(key: MetricKey.powerSystem, name: String(localized: "시스템 전체"), color: MetricColor.total.color, peak: true),
            ], minYMax: 5, axis: .power, value: { Fmt.watts($0, decimals: 1) }),
        ]
        if cpuRecorded {
            // CPU + GPU + ANE stack up to the SoC package; DRAM is measured separately and gets its own lane.
            lanes.append(LaneSpec(id: "soc", title: String(localized: "SoC 패키지"), series: [
                SeriesSpec(key: MetricKey.cpuPower, name: "CPU", color: MetricColor.cpu.color, peak: true),
                SeriesSpec(key: MetricKey.gpuPower, name: "GPU", color: MetricColor.gpu.color, peak: true),
                SeriesSpec(key: MetricKey.powerANE, name: String(localized: "뉴럴 엔진"), color: MetricColor.ane.color, peak: true, short: "ANE"),
            ], stacked: true, minYMax: 2, axis: .power, value: { Fmt.watts($0) },
                                  headlineKey: MetricKey.powerPackage))
            if store.history.hasValues(MetricKey.powerDRAM, window: window) {
                lanes.append(LaneSpec(id: "dram", title: "DRAM", series: [
                    SeriesSpec(key: MetricKey.powerDRAM, name: "DRAM", color: MetricColor.dram.color, fill: false),
                ], minYMax: 0.5, axis: .power, value: { Fmt.watts($0) }))
            }
        } else {
            lanes.append(LaneSpec(id: "gpu", title: "GPU", series: [
                SeriesSpec(key: MetricKey.gpuPower, name: "GPU", color: MetricColor.gpu.color, fill: false),
            ], minYMax: 1, axis: .power, value: { Fmt.watts($0) }))
        }
        return lanes
    }
}

/// SoC power as a hierarchy: the package and the parts it is made of, with DRAM listed apart from it.
/// Bars show each part's share of the package.
private struct SoCBreakdown: View {
    let power: PowerSample
    /// Core kinds of the chip, fastest first.
    let kinds: [CoreKind]

    /// Component names already shown here; the Energy Model section lists only when it adds detail.
    static let summarized: Set<String> = ["CPU Energy", "GPU Energy", "ANE", "DRAM", "ECPU", "PCPU", "MCPU0", "MCPU1"]

    private struct Line: Identifiable {
        var id: String { name }
        let name: String
        let watts: Double?
        let level: Int
        var color: Color?
    }

    var body: some View {
        let package = power.package
        let lines = makeLines()
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(lines) { line in
                GridRow {
                    HStack(spacing: 6) {
                        if let color = line.color {
                            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9)
                        }
                        Text(line.name)
                            .fontWeight(line.level == 0 ? .medium : .regular)
                    }
                    .padding(.leading, CGFloat(line.level) * 18)
                    ReservedText(Fmt.watts(line.watts), template: "00.00 W")
                        .monospacedDigit()
                        .gridColumnAlignment(.trailing)
                    if let package, package > 0, let watts = line.watts, line.id != "DRAM" {
                        MeterBar(fraction: watts / package, color: line.color ?? MetricColor.total.color, height: 5)
                            .frame(width: 200)
                    } else {
                        Color.clear.frame(width: 200, height: 5)
                    }
                }
            }
        }
        .font(.body)
    }

    private func makeLines() -> [Line] {
        var lines = [
            Line(name: String(localized: "SoC 패키지"), watts: power.package, level: 0),
            Line(name: "CPU", watts: power.cpu, level: 1, color: MetricColor.cpu.color),
        ]
        // With the helper connected these rows stay put; a sample without the Energy Model read shows "–" in them.
        let helper = power.source.isAvailable
        for kind in kinds where helper || power.coreKinds[kind] != nil {
            lines.append(Line(name: clusterTitle(kind), watts: power.coreKinds[kind], level: 2))
        }
        lines += [
            Line(name: "GPU", watts: power.gpu, level: 1, color: MetricColor.gpu.color),
            Line(name: String(localized: "뉴럴 엔진"), watts: power.ane, level: 1, color: MetricColor.ane.color),
        ]
        if helper || power.dram != nil {
            lines.append(Line(name: "DRAM", watts: power.dram, level: 0, color: MetricColor.dram.color))
        }
        return lines
    }
}

private struct ComponentList: View {
    let names: [String]
    let components: [PowerComponent]

    /// The kind behind the hardware's "P" channels.
    private static let fastest: CoreKind = SystemInfoProvider.hasSuperCores ? .superCore : .performance

    private static let names: [String: String] = [
        "CPU Energy": String(localized: "CPU 전체"), "ECPU": String(localized: "효율 코어"),
        "PCPU": clusterTitle(fastest), "ECPM": String(localized: "효율 코어 공용부"),
        "PCPM": fastest == .superCore ? String(localized: "슈퍼 코어 공용부") : String(localized: "성능 코어 공용부"),
        "MCPU0": "\(clusterTitle(.performance)) 1", "MCPU1": "\(clusterTitle(.performance)) 2",
        "MCPM0": "\(String(localized: "성능 코어 공용부")) 1", "MCPM1": "\(String(localized: "성능 코어 공용부")) 2", "GPU Energy": "GPU", "GPU": "GPU (PMP)", "GPU SRAM": "GPU SRAM",
        "ANE": String(localized: "뉴럴 엔진"), "DRAM": "DRAM", "DISP": String(localized: "디스플레이 엔진"),
        "DISPEXT": String(localized: "외부 디스플레이 엔진"), "ISP": String(localized: "이미지 신호 처리기"),
        "AVE": String(localized: "비디오 인코더"), "VDEC": String(localized: "비디오 디코더"),
        "AMCC": String(localized: "메모리 컨트롤러"), "DCS": String(localized: "DRAM 컨트롤러"),
        "SOC_AON": String(localized: "SoC 상시 전원부"), "SOC_REST": String(localized: "SoC 기타"),
    ]

    /// M5 chips number the channels of their first die ("AMCC0", "DRAM0").
    private static func title(_ channel: String) -> String {
        names[channel] ?? (channel.hasSuffix("0") ? names[String(channel.dropLast())] : nil) ?? channel
    }

    var body: some View {
        let watts = Dictionary(components.map { ($0.name, $0.watts) }, uniquingKeysWith: { a, _ in a })
        let top = max(components.map(\.watts).max() ?? 1, 0.001)
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: Space.row) {
            GridRow {
                Text("구성 요소")
                Text("채널")
                Text("전력").gridColumnAlignment(.trailing)
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            ForEach(names.prefix(24), id: \.self) { name in
                GridRow {
                    Text(ComponentList.title(name)).lineLimit(1)
                    Text(name).font(.callout.monospaced()).foregroundStyle(.secondary)
                    ReservedText(Fmt.watts(watts[name]), template: "00.00 W").monospacedDigit()
                    MeterBar(fraction: (watts[name] ?? 0) / top, color: MetricColor.total.color, height: 5)
                        .frame(width: 200)
                }
            }
        }
        .font(.callout)
    }
}

/// All SMC power keys, highest first, read down the first column and then the second.
private struct RailList: View {
    let rails: [SensorReading]

    var body: some View {
        let half = (rails.count + 1) / 2
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 48) {
                RailColumn(rails: Array(rails.prefix(half)))
                RailColumn(rails: Array(rails.dropFirst(half)))
            }
            RailColumn(rails: rails)
        }
    }
}

private struct RailColumn: View {
    let rails: [SensorReading]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 4) {
            GridRow {
                Text("센서")
                Text("키")
                Text("전력").gridColumnAlignment(.trailing)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            ForEach(rails) { sensor in
                GridRow {
                    // Keys without a published meaning are labelled generically; the key is the identifier.
                    Text(sensor.name)
                        .foregroundStyle(sensor.name == String(localized: "전원 레일") ? .secondary : .primary)
                        .lineLimit(1)
                    Text(sensor.key)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                    ReservedText(Fmt.watts(sensor.value), template: "00.00 W")
                        .monospacedDigit()
                        .foregroundStyle(abs(sensor.value) < 0.005 ? .secondary : .primary)
                }
            }
        }
        .font(.callout)
    }
}

struct BatterySection: View {
    let battery: BatterySample

    var body: some View {
        VStack(alignment: .leading, spacing: Space.group) {
            SectionHeader(title: String(localized: "배터리"), detail: battery.isCharging ? String(localized: "충전 중") : battery.externalConnected ? String(localized: "전원 연결됨") : String(localized: "배터리 사용 중")) {
                Text(Fmt.percent(battery.percent)).font(.title3).monospacedDigit()
            }
            CapacityBar(fraction: battery.percent, tint: battery.percent < 0.2 ? .red : .green)
                .frame(maxWidth: 480)
            PropertyList(items: [
                .init(String(localized: "최대 용량"), Fmt.percent(battery.health, decimals: 1)),
                .init(String(localized: "충전 횟수"), battery.cycleCount.map { Fmt.count($0) } ?? Fmt.dash),
                .init(String(localized: "용량"), "\(battery.currentCapacity.map { Fmt.count($0) } ?? Fmt.dash) / \(battery.maxCapacity.map { Fmt.count($0) } ?? Fmt.dash) mAh"),
                .init(String(localized: "설계 용량"), "\(battery.designCapacity.map { Fmt.count($0) } ?? Fmt.dash) mAh"),
                .init(String(localized: "온도"), Fmt.temperature(battery.temperature, precise: true)),
                .init(String(localized: "전압"), Fmt.voltage(battery.voltage)),
                .init(String(localized: "전류"), Fmt.current(battery.amperage)),
                .init(String(localized: "전력"), Fmt.power(battery.power)),
                .init(String(localized: "남은 시간"), battery.timeRemaining.map { String(localized: "\($0 / 60)시간 \($0 % 60)분") } ?? Fmt.dash),
                .init(String(localized: "어댑터"), battery.adapterWatts.map { "\($0) W" + (battery.adapterName.map { " · \($0)" } ?? "") } ?? String(localized: "연결 안 됨")),
            ])
        }
    }
}
