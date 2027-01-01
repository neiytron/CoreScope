import SwiftUI
import AppKit

enum RowFormat {
    case temperature, power, voltage, current, rpm, frequency, percent, bytes, rate

    func format(_ value: Double?) -> String {
        guard let value, value.isFinite else { return Fmt.dash }
        switch self {
        case .temperature: return Fmt.temperature(value, precise: true)
        case .power: return Fmt.power(value)
        case .voltage: return Fmt.voltage(value)
        case .current: return Fmt.current(value)
        case .rpm: return Fmt.rpm(value)
        case .frequency: return Fmt.frequency(value)
        case .percent: return Fmt.percentValue(value, decimals: 1)
        case .bytes: return Fmt.bytes(value)
        case .rate: return Fmt.rate(value)
        }
    }

    var axis: Fmt.Axis {
        switch self {
        case .temperature: return .temperature
        case .power: return .power
        case .voltage, .current: return .plain
        case .rpm: return .rpm
        case .frequency: return .frequency
        case .percent: return .percent
        case .bytes: return .bytes
        case .rate: return .rate
        }
    }

    var kindTitle: String {
        switch self {
        case .temperature: return String(localized: "온도")
        case .power: return String(localized: "전력")
        case .voltage: return String(localized: "전압")
        case .current: return String(localized: "전류")
        case .rpm: return String(localized: "팬 속도")
        case .frequency: return String(localized: "클럭")
        case .percent: return String(localized: "사용률")
        case .bytes: return String(localized: "용량")
        case .rate: return String(localized: "처리량")
        }
    }

    init(_ kind: SensorKind) {
        switch kind {
        case .temperature: self = .temperature
        case .power: self = .power
        case .voltage: self = .voltage
        case .current: self = .current
        case .fan: self = .rpm
        }
    }
}

struct SensorRow: Identifiable, Hashable {
    let id: String
    let name: String
    /// Where the value comes from ("SMC", "HID", "IOReport", "집계" …) and its key there.
    var source: String?
    var key: String?
    var metricKey: String?
    var format: RowFormat?
    var systemImage: String?
    var sensorID: String?
    /// "CPU · Apple M4 › 온도", filled in for leaves.
    var path: String?
    var children: [SensorRow]?

    var isGroup: Bool { children != nil }
    var isTopLevel: Bool { id.hasPrefix("dev.") || id == SensorRow.favoritesID }
    var searchText: String { [name, source ?? "", key ?? "", "\(source ?? "") \(key ?? "")"].joined(separator: "\n").lowercased() }

    static let favoritesID = "favorites"

    func copy(id: String) -> SensorRow {
        SensorRow(id: id, name: name, source: source, key: key, metricKey: metricKey, format: format,
                  systemImage: systemImage, sensorID: sensorID, path: path, children: children)
    }

    static func == (a: SensorRow, b: SensorRow) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct SensorsPage: View {
    @Environment(MonitorStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Bindable var state: SensorsViewState

    var body: some View {
        let _ = store.tick
        let built = SensorTreeBuilder(store: store, includeHID: settings.showHIDSensors).build()
        let allLeaves = built.flatMap(SensorsPage.leaves)
        let favorites = state.favorites.compactMap { key in
            allLeaves.first { $0.metricKey == key }.map { $0.copy(id: "fav.\($0.id)") }
        }
        let tree = filtered((favorites.isEmpty ? [] : [SensorRow(id: SensorRow.favoritesID, name: String(localized: "즐겨찾기"), systemImage: "star",
                                                                children: favorites)]) + built)
        let leaves = tree.flatMap(SensorsPage.leaves)
        Table(of: SensorRow.self, selection: $state.selection) {
            // The name column takes whatever width is left; value columns keep a fixed, comparable width.
            TableColumn(String(localized: "column.sensor", defaultValue: "센서")) { row in nameCell(row) }
                .width(min: 170)
            TableColumn("현재") { row in valueCell(row, \.current, emphasized: true) }
                .width(74)
                .alignment(.numeric)
            TableColumn("최소") { row in valueCell(row, \.min) }
                .width(68)
                .alignment(.numeric)
            TableColumn("최대") { row in valueCell(row, \.max) }
                .width(68)
                .alignment(.numeric)
            TableColumn("평균") { row in valueCell(row, \.avg) }
                .width(68)
                .alignment(.numeric)
            TableColumn("출처") { row in
                Text(row.source ?? "").font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    .help(row.source ?? "")
            }
            .width(min: 80, ideal: 84)
            TableColumn("키") { row in
                Text(row.key ?? "").font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .width(min: 40, ideal: 56)
        } rows: {
            ForEach(tree) { top in
                DisclosureTableRow(top, isExpanded: expansion(top.id)) {
                    ForEach(top.children ?? []) { child in
                        if child.isGroup {
                            DisclosureTableRow(child, isExpanded: expansion(child.id)) {
                                ForEach(child.children ?? []) { leaf in TableRow(leaf) }
                            }
                        } else {
                            TableRow(child)
                        }
                    }
                }
            }
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds(.disabled)
        .contextMenu(forSelectionType: SensorRow.ID.self) { ids in
            let rows = leaves.filter { ids.contains($0.id) }
            if !rows.isEmpty {
                Button("값 복사") { copy(rows) }
                if rows.count == 1, let key = rows[0].metricKey {
                    Button(state.favorites.contains(key) ? String(localized: "즐겨찾기에서 제거") : String(localized: "즐겨찾기에 추가")) { state.toggleFavorite(key) }
                }
                let sensors = rows.filter { $0.sensorID != nil }
                if !sensors.isEmpty {
                    Button(sensors.count == 1 ? String(localized: "메뉴 막대에 추가") : String(localized: "메뉴 막대에 \(sensors.count)개 추가")) { addToMenuBar(sensors) }
                }
                Divider()
                Button("최소·최대 초기화") { reset(rows) }
            }
        }
        .onCopyCommand {
            let rows = leaves.filter { $0.id == state.selection }
            return rows.isEmpty ? [] : [NSItemProvider(object: tsv(rows) as NSString)]
        }
        // The page column's width and position, beside the inspector when it is open.
        .pageColumnWidth()
        .searchable(text: $state.search, placement: .toolbar, prompt: "이름, 출처 또는 키")
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("모두 펼치기") { state.collapsed = [] }
                    Button("모두 접기") { state.collapsed = Set(tree.flatMap { [$0.id] + ($0.children ?? []).filter(\.isGroup).map(\.id) }) }
                    Divider()
                    Button("모든 센서의 최소·최대 초기화") { store.resetStats() }
                    Divider()
                    Toggle("HID 센서 포함", isOn: Binding(get: { settings.showHIDSensors }, set: { settings.showHIDSensors = $0 }))
                } label: {
                    Label("보기 옵션", systemImage: "ellipsis.circle")
                }
                .help("보기 옵션")
            }
            ToolbarItem {
                Button { state.showInspector.toggle() } label: { Label("인스펙터", systemImage: "sidebar.right") }
                    .help(state.showInspector ? String(localized: "인스펙터 가리기") : String(localized: "인스펙터 보기"))
            }
        }
        .inspector(isPresented: $state.showInspector) {
            SensorInspector(state: state, row: leaves.first { $0.id == state.selection })
                .inspectorColumnWidth(min: 240, ideal: 260, max: 460)
        }
        .onAppear { store.detailConsumers += 1 }
        .onDisappear { store.detailConsumers -= 1 }
    }

    static func leaves(_ row: SensorRow) -> [SensorRow] {
        guard let children = row.children else { return [row] }
        return children.flatMap(leaves)
    }

    // MARK: Cells

    @ViewBuilder
    private func nameCell(_ row: SensorRow) -> some View {
        if row.isGroup {
            HStack(spacing: 6) {
                if let image = row.systemImage {
                    Image(systemName: image)
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                }
                Text(row.name)
                    .fontWeight(row.isTopLevel ? .semibold : .medium)
                    .lineLimit(1)
                if !row.isTopLevel, let count = row.children?.count {
                    Text("\(count)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        } else {
            // Leaves reserve the same symbol slot as groups, so a child's text always starts right of its parent's.
            HStack(spacing: 6) {
                Group {
                    if let key = row.metricKey, state.favorites.contains(key), !row.id.hasPrefix("fav.") {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("즐겨찾기")
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 18, height: 12)
                Text(row.name).lineLimit(1).truncationMode(.middle)
            }
            .help(row.name)
        }
    }

    private struct Values {
        var current: Double?
        var min: Double?
        var max: Double?
        var avg: Double?
    }

    private func values(_ row: SensorRow) -> Values {
        guard let key = row.metricKey else { return Values() }
        let stat = store.sensorStats[key]
        return Values(current: store.snapshot.metrics[key], min: stat?.min, max: stat?.max, avg: stat?.average)
    }

    @ViewBuilder
    private func valueCell(_ row: SensorRow, _ path: KeyPath<Values, Double?>, emphasized: Bool = false) -> some View {
        if let format = row.format {
            Text(format.format(values(row)[keyPath: path]))
                .monospacedDigit()
                .foregroundStyle(emphasized ? .primary : .secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            Text("")
        }
    }

    private func expansion(_ id: String) -> Binding<Bool> {
        Binding(get: {
            // While searching every group is open, so no match hides inside a collapsed group.
            !state.search.trimmingCharacters(in: .whitespaces).isEmpty || !state.collapsed.contains(id)
        }, set: { expanded in
            if expanded { state.collapsed.remove(id) } else { state.collapsed.insert(id) }
        })
    }

    // MARK: Actions

    private func tsv(_ rows: [SensorRow]) -> String {
        rows.map { row in
            let v = values(row)
            let f = row.format ?? .percent
            return [row.name, f.format(v.current), f.format(v.min), f.format(v.max), f.format(v.avg), row.source ?? "", row.key ?? ""]
                .joined(separator: "\t")
        }.joined(separator: "\n")
    }

    private func copy(_ rows: [SensorRow]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(tsv(rows), forType: .string)
    }

    private func addToMenuBar(_ rows: [SensorRow]) {
        for row in rows {
            guard let sensorID = row.sensorID,
                  !settings.menuBarItems.contains(where: { $0.metric == .sensor && $0.sensorID == sensorID }) else { continue }
            settings.menuBarItems.append(MenuBarItemConfig(metric: .sensor, sensorID: sensorID, sensorName: row.name))
        }
    }

    private func reset(_ rows: [SensorRow]) {
        for key in rows.compactMap(\.metricKey) { store.sensorStats[key] = nil }
    }

    // MARK: Search

    private func filtered(_ tree: [SensorRow]) -> [SensorRow] {
        let query = state.search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return tree }
        func prune(_ row: SensorRow) -> SensorRow? {
            if row.searchText.contains(query) { return row }
            guard let children = row.children else { return nil }
            let kept = children.compactMap(prune)
            guard !kept.isEmpty else { return nil }
            var copy = row
            copy.children = kept
            return copy
        }
        return tree.compactMap(prune)
    }
}

/// The selected sensor: what it is, where it stands now and over the session, and its history.
private struct SensorInspector: View {
    @Environment(MonitorStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Bindable var state: SensorsViewState
    let row: SensorRow?

    var body: some View {
        if let row, let key = row.metricKey, let format = row.format {
            let stat = store.sensorStats[key]
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.name).font(.headline)
                        if let path = row.path {
                            Text(path).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text(format.format(store.snapshot.metrics[key]))
                            .font(.title)
                            .monospacedDigit()
                        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 2) {
                            GridRow {
                                Text("최소")
                                Text("최대")
                                Text("평균")
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            GridRow {
                                Text(format.format(stat?.min))
                                Text(format.format(stat?.max))
                                Text(format.format(stat?.average))
                            }
                            .monospacedDigit()
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("기록").font(.headline)
                            Spacer()
                            rangePicker
                        }
                        // Domain per kind: temperature, voltage and current fitted around the data; the rest from zero.
                        let fitted = format == .temperature || format == .voltage || format == .current
                        SingleHistoryChart(spec: LaneSpec(id: key, title: row.name, series: [
                            SeriesSpec(key: key, name: row.name, color: MetricColor.neutral.color, fill: !fitted, peak: format == .rate),
                        ], yRange: format == .percent ? 0...100 : nil, minYMax: 0.001, binary: format == .bytes || format == .rate,
                           fitted: fitted, axis: format.axis, value: { format.format($0) }), height: 200)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("정보").font(.headline)
                        PropertyList(items: info(row, format: format))
                    }

                    // Side by side when they fit; stacked when longer translations would overflow a narrow inspector.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { actionButtons(row, key: key) }
                        VStack(alignment: .leading, spacing: 8) { actionButtons(row, key: key) }
                    }
                    .controlSize(.small)
                }
                .padding(16)
            }
        } else {
            ContentUnavailableView("선택한 센서 없음", systemImage: "thermometer.medium")
        }
    }

    @ViewBuilder
    private func actionButtons(_ row: SensorRow, key: String) -> some View {
        let favorite = state.favorites.contains(key)
        Button(favorite ? String(localized: "즐겨찾기에서 제거") : String(localized: "즐겨찾기에 추가")) { state.toggleFavorite(key) }
        if let sensorID = row.sensorID {
            let pinned = settings.menuBarItems.contains { $0.metric == .sensor && $0.sensorID == sensorID }
            Button(pinned ? String(localized: "메뉴 막대에 표시 중") : String(localized: "메뉴 막대에 추가")) {
                settings.menuBarItems.append(MenuBarItemConfig(metric: .sensor, sensorID: sensorID, sensorName: row.name))
            }
            .disabled(pinned)
        }
    }

    private var rangePicker: some View {
        @Bindable var settings = settings
        return Picker("기간", selection: $settings.chartWindow) {
            ForEach(TimeRange.allCases) { Text($0.title).tag($0.rawValue) }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .help("그래프 기간 (⌥⌘1–5)")
    }

    private func info(_ row: SensorRow, format: RowFormat) -> [PropertyList.Item] {
        var items = [PropertyList.Item(String(localized: "종류"), format.kindTitle)]
        if let source = row.source { items.append(.init(String(localized: "출처"), source)) }
        if let key = row.key { items.append(.init(String(localized: "키"), key)) }
        return items
    }
}

/// Builds the HWMonitor-style hierarchy: device → category → sensor.
struct SensorTreeBuilder {
    let store: MonitorStore
    let includeHID: Bool

    /// CPU, cluster, ANE and DRAM power always come from Energy Model channels (read by the helper, or by the app in
    /// step with the helper's powermetrics). The GPU figure is powermetrics' own while the helper runs it.
    /// Where the SoC power figures come from: Energy Model channels (with their channel names) when the helper reads
    /// them or the app reads them in step with its powermetrics; powermetrics' own figures otherwise.
    private var energySource: (source: String, channels: Bool) {
        let p = store.snapshot.power
        return p.energyModel || !p.source.isAvailable ? ("IOReport", true) : ("powermetrics", false)
    }

    private var gpuPowerSource: (source: String, key: String?) {
        store.snapshot.power.gpuFromPowermetrics ? ("powermetrics", nil) : ("IOReport", "GPU Energy")
    }

    private func leaf(_ name: String, key metric: String, format: RowFormat, source: String? = nil, key: String? = nil) -> SensorRow? {
        guard store.snapshot.metrics[metric] != nil || store.history.has(metric) else { return nil }
        return SensorRow(id: metric, name: name, source: source, key: key, metricKey: metric, format: format)
    }

    /// Sensor leaves; identical base names are numbered in key order ("성능 코어 영역 1…39").
    private func sensorLeaves(_ sensors: [SensorReading]) -> [SensorRow] {
        let sorted = sensors.sorted { $0.key < $1.key }
        var totals: [String: Int] = [:]
        for s in sorted { totals[s.name, default: 0] += 1 }
        var seen: [String: Int] = [:]
        return sorted.map { s in
            seen[s.name, default: 0] += 1
            let name = (totals[s.name] ?? 0) > 1 ? "\(s.name) \(seen[s.name]!)" : s.name
            return SensorRow(id: MetricKey.sensor(s.id), name: name, source: s.source.rawValue, key: s.key,
                             metricKey: MetricKey.sensor(s.id), format: RowFormat(s.kind), sensorID: s.id)
        }
    }

    /// `key` keeps the identifier (and so the saved collapsed state) stable across languages and shortened names.
    private func category(_ device: String, _ key: String, _ name: String, _ image: String, _ rows: [SensorRow?]) -> SensorRow? {
        let children = rows.compactMap { $0 }
        guard !children.isEmpty else { return nil }
        return SensorRow(id: "cat.\(device).\(key)", name: name, systemImage: image, children: children)
    }

    private func device(_ id: String, _ name: String, _ image: String, _ categories: [SensorRow?]) -> SensorRow? {
        let children = categories.compactMap { $0 }.map { category -> SensorRow in
            var c = category
            c.children = category.children?.map { leaf in
                var l = leaf
                l.path = "\(name) › \(category.name)"
                return l
            }
            return c
        }
        guard !children.isEmpty else { return nil }
        return SensorRow(id: "dev.\(id)", name: name, systemImage: image, children: children)
    }

    func build() -> [SensorRow] {
        let s = store.snapshot
        let info = store.info
        let sensors = s.sensors.filter { includeHID || $0.source == .smc }
        let clusters = orderedClusters(info.clusters)
        func temps(_ groups: [SensorGroup]) -> [SensorReading] {
            sensors.filter { $0.kind == .temperature && groups.contains($0.group) }
        }
        let orderedCores = clusters.flatMap { c in info.cores.filter { c.coreIDs.contains($0.id) } }
        let energy = energySource.source
        let showsChannels = energySource.channels
        let channel = { (name: String) -> String? in showsChannels ? name : nil }

        var devices: [SensorRow?] = []
        devices.append(device("cpu", "CPU · \(info.chipName)", "cpu", [
            category("cpu", "온도", String(localized: "온도"), "thermometer.medium",
                     [leaf(String(localized: "CPU 평균"), key: MetricKey.cpuTempAvg, format: .temperature, source: String(localized: "집계")),
                      leaf(String(localized: "CPU 최고"), key: MetricKey.cpuTempMax, format: .temperature, source: String(localized: "집계"))]
                     + info.coreKinds.filter { $0 != .other }.map {
                        leaf(String(localized: "\(clusterTitle($0)) 평균"), key: MetricKey.kindTemp($0), format: .temperature, source: String(localized: "집계"))
                     }),
            category("cpu", "슈퍼 코어 영역 센서", String(localized: "슈퍼 코어 영역"), "thermometer.variable", sensorLeaves(temps([.cpuSuper]))),
            category("cpu", "성능 코어 영역 센서", String(localized: "성능 코어 영역"), "thermometer.variable", sensorLeaves(temps([.cpuPerformance]))),
            category("cpu", "효율 코어 영역 센서", String(localized: "효율 코어 영역"), "thermometer.variable", sensorLeaves(temps([.cpuEfficiency]))),
            category("cpu", "CPU 센서", String(localized: "CPU 센서"), "thermometer.variable", sensorLeaves(temps([.cpu]))),
            category("cpu", "클럭", String(localized: "클럭"), "waveform.path.ecg",
                     clusters.map { leaf(clusterName($0, in: clusters), key: MetricKey.clusterFreq($0.id), format: .frequency, source: "IOReport") }
                     + orderedCores.map { leaf(String(localized: "코어 \($0.id)"), key: MetricKey.coreFreq($0.id), format: .frequency, source: "IOReport") }),
            category("cpu", "사용률", String(localized: "사용률"), "chart.bar",
                     [leaf(String(localized: "CPU 전체"), key: MetricKey.cpuTotal, format: .percent),
                      leaf(String(localized: "사용자"), key: MetricKey.cpuUser, format: .percent),
                      leaf(String(localized: "시스템"), key: MetricKey.cpuSystem, format: .percent)]
                     + clusters.map { leaf(clusterName($0, in: clusters), key: MetricKey.clusterUsage($0.id), format: .percent) }
                     + orderedCores.map { leaf(String(localized: "코어 \($0.id)"), key: MetricKey.core($0.id), format: .percent) }),
            category("cpu", "전력", String(localized: "전력"), "bolt",
                     [leaf(String(localized: "CPU 전체"), key: MetricKey.cpuPower, format: .power, source: energy, key: channel("CPU Energy"))]
                     + clusters.map { leaf(clusterName($0, in: clusters), key: MetricKey.clusterPower($0.id), format: .power, source: energy,
                                           key: $0.energyChannel.flatMap(channel)) }),
        ]))

        devices.append(device("gpu", "GPU · \(info.gpuName ?? "GPU")", "square.stack.3d.up", [
            category("gpu", "온도", String(localized: "온도"), "thermometer.medium", [
                leaf(String(localized: "GPU 평균"), key: MetricKey.gpuTempAvg, format: .temperature, source: String(localized: "집계")),
                leaf(String(localized: "GPU 최고"), key: MetricKey.gpuTempMax, format: .temperature, source: String(localized: "집계")),
            ]),
            category("gpu", "GPU 영역 센서", String(localized: "GPU 영역"), "thermometer.variable", sensorLeaves(temps([.gpu]))),
            category("gpu", "클럭", String(localized: "클럭"), "waveform.path.ecg", [leaf("GPU", key: MetricKey.gpuFreq, format: .frequency, source: "IOReport", key: "GPUPH")]),
            category("gpu", "사용률", String(localized: "사용률"), "chart.bar", [
                leaf(String(localized: "장치"), key: MetricKey.gpuUtil, format: .percent, source: "IOAccelerator"),
                leaf(String(localized: "렌더러"), key: MetricKey.gpuRenderer, format: .percent, source: "IOAccelerator"),
                leaf(String(localized: "타일러"), key: MetricKey.gpuTiler, format: .percent, source: "IOAccelerator"),
            ]),
            category("gpu", "전력", String(localized: "전력"), "bolt", [leaf("GPU", key: MetricKey.gpuPower, format: .power, source: gpuPowerSource.source,
                                                 key: gpuPowerSource.key)]),
            category("gpu", "메모리", String(localized: "메모리"), "memorychip", [leaf(String(localized: "사용 중"), key: MetricKey.gpuMemory, format: .bytes, source: "IOAccelerator")]),
        ]))

        devices.append(device("mem", String(localized: "메모리 · \(Fmt.bytes(info.physicalMemory, decimals: 0))") + (info.memoryType.map { " \($0)" } ?? ""), "memorychip", [
            category("mem", "온도", String(localized: "온도"), "thermometer.medium", sensorLeaves(temps([.memory]))),
            category("mem", "사용량", String(localized: "사용량"), "chart.bar", [
                leaf(String(localized: "사용률"), key: MetricKey.memUsedPct, format: .percent),
                leaf(String(localized: "사용 중"), key: MetricKey.memUsed, format: .bytes),
                leaf(String(localized: "앱 메모리"), key: MetricKey.memApp, format: .bytes),
                leaf(String(localized: "와이어드 메모리"), key: MetricKey.memWired, format: .bytes),
                leaf(String(localized: "압축됨"), key: MetricKey.memCompressed, format: .bytes),
                leaf(String(localized: "캐시된 파일"), key: MetricKey.memCached, format: .bytes),
                leaf(String(localized: "스왑 사용"), key: MetricKey.swapUsed, format: .bytes),
            ]),
        ]))

        devices.append(device("ssd", String(localized: "저장 장치"), "internaldrive", [
            category("ssd", "온도", String(localized: "온도"), "thermometer.medium", sensorLeaves(temps([.storage]))),
            category("ssd", "처리량", String(localized: "처리량"), "arrow.up.arrow.down", [
                leaf(String(localized: "읽기"), key: MetricKey.diskRead, format: .rate),
                leaf(String(localized: "쓰기"), key: MetricKey.diskWrite, format: .rate),
            ]),
        ]))

        let smcRails = sensors.filter { $0.source == .smc && $0.group == .mainboard }
        devices.append(device("board", String(localized: "메인보드 · 전원부"), "bolt.horizontal", [
            category("board", "전력", String(localized: "전력"), "bolt", [leaf(String(localized: "시스템 전체"), key: MetricKey.powerSystem, format: .power, source: "SMC", key: "PSTR"),
                                              leaf(String(localized: "SoC 패키지"), key: MetricKey.powerPackage, format: .power, source: String(localized: "집계")),
                                              leaf(String(localized: "뉴럴 엔진"), key: MetricKey.powerANE, format: .power, source: energy, key: channel("ANE")),
                                              leaf("DRAM", key: MetricKey.powerDRAM, format: .power, source: energy, key: channel("DRAM"))]
                     + sensorLeaves(smcRails.filter { $0.kind == .power && $0.key != "PSTR" })),
            category("board", "전압", String(localized: "전압"), "bolt.badge.clock", sensorLeaves(smcRails.filter { $0.kind == .voltage })),
            category("board", "전류", String(localized: "전류"), "alternatingcurrent", sensorLeaves(smcRails.filter { $0.kind == .current })),
            category("board", "팬", String(localized: "팬"), "fan", sensorLeaves(sensors.filter { $0.kind == .fan })),
        ]))

        devices.append(device("soc", String(localized: "SoC · 전원 관리 · 기타"), "square.grid.3x3", [
            category("soc", "SoC 영역 센서", String(localized: "SoC 영역"), "thermometer.variable", sensorLeaves(temps([.soc]))),
            category("soc", "전원 관리 IC (PMU)", String(localized: "전원 관리 IC (PMU)"), "thermometer.variable", sensorLeaves(temps([.pmu]))),
            category("soc", "무선 모듈", String(localized: "무선 모듈"), "wifi", sensorLeaves(temps([.wireless]))),
            category("soc", "기타 온도 센서", String(localized: "기타 온도"), "thermometer.variable", sensorLeaves(temps([.other]))),
        ]))

        devices.append(device("bat", String(localized: "배터리"), "battery.75percent", [
            category("bat", "상태", String(localized: "상태"), "battery.75percent", [leaf(String(localized: "충전량"), key: MetricKey.batteryPercent, format: .percent)]
                     + sensorLeaves(sensors.filter { $0.group == .battery })),
        ]))

        return devices.compactMap { $0 }
    }
}
