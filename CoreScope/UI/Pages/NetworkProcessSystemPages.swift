import SwiftUI
import AppKit

/// Network and disk throughput side by side, then the interfaces and the volumes they are made of.
struct NetworkDiskPage: View {
    @Environment(MonitorStore.self) private var store

    var body: some View {
        let s = store.snapshot
        PageColumn {
            // Receive (read) above the zero line and send (write) below it, so the two directions never hide each other.
            HistoryGrid(lanes: [
                LaneSpec(id: "net", title: String(localized: "네트워크"), series: [
                    SeriesSpec(key: MetricKey.netRx, name: String(localized: "수신"), color: MetricColor.received.color, peak: true),
                    SeriesSpec(key: MetricKey.netTx, name: String(localized: "송신"), color: MetricColor.sent.color, peak: true),
                ], minYMax: 64 * 1024, binary: true, axis: .rate, value: { Fmt.rate($0) }, mirrored: true),
                LaneSpec(id: "disk", title: String(localized: "디스크"), series: [
                    SeriesSpec(key: MetricKey.diskRead, name: String(localized: "읽기"), color: MetricColor.received.color, peak: true),
                    SeriesSpec(key: MetricKey.diskWrite, name: String(localized: "쓰기"), color: MetricColor.sent.color, peak: true),
                ], minYMax: 1024 * 1024, binary: true, axis: .rate, value: { Fmt.rate($0) },
                         notes: [LaneNote(label: String(localized: "읽기 IOPS"), value: Fmt.count(Int(s.disk.readOpsRate.rounded())), template: "0,000"),
                                 LaneNote(label: String(localized: "쓰기 IOPS"), value: Fmt.count(Int(s.disk.writeOpsRate.rounded())), template: "0,000")],
                         mirrored: true),
            ])
            InterfaceTable(interfaces: s.network.interfaces)
            VolumeTable(volumes: s.volumes)
        }
    }
}

private struct InterfaceTable: View {
    let interfaces: [NetworkInterfaceSample]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 24, verticalSpacing: Space.row) {
            GridRow {
                Text("인터페이스")
                Text("상태")
                Text("주소").frame(maxWidth: .infinity, alignment: .leading)
                Text("수신").gridColumnAlignment(.trailing)
                Text("송신").gridColumnAlignment(.trailing)
                Text("누적 수신").gridColumnAlignment(.trailing)
                Text("누적 송신").gridColumnAlignment(.trailing)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(interfaces) { iface in
                GridRow {
                    Text(iface.displayName).lineLimit(1)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(iface.isUp ? Color.green : Color(nsColor: .tertiaryLabelColor))
                            .frame(width: 7, height: 7)
                        (iface.isUp ? Text("활성") : Text("비활성")).foregroundStyle(.secondary)
                    }
                    Text(iface.addresses.isEmpty ? Fmt.dash : iface.addresses.joined(separator: "\n"))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ReservedText(Fmt.rate(iface.rxRate), template: "000.0 KB/s").monospacedDigit()
                    ReservedText(Fmt.rate(iface.txRate), template: "000.0 KB/s").monospacedDigit()
                    Text(Fmt.bytes(iface.rxTotal)).monospacedDigit().foregroundStyle(.secondary)
                    Text(Fmt.bytes(iface.txTotal)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
        .font(.callout)
    }
}

private struct VolumeTable: View {
    let volumes: [VolumeInfo]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
            GridRow {
                // The name column takes the spare width, so the table spans the page column like the interface table.
                Text("볼륨").frame(maxWidth: .infinity, alignment: .leading)
                Text("형식")
                Text("사용량")
                Color.clear.frame(width: 1, height: 1)
                Text("사용 가능").gridColumnAlignment(.trailing)
                Text("전체").gridColumnAlignment(.trailing)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(volumes) { volume in
                GridRow {
                    Label(volume.name, systemImage: volume.isInternal ? "internaldrive" : "externaldrive")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(volume.format).foregroundStyle(.secondary)
                    MeterBar(fraction: volume.usedFraction, color: volume.usedFraction > 0.9 ? .red : .blue, height: 6)
                        .frame(width: 200, height: 6)
                    Text(Fmt.percent(volume.usedFraction))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .gridColumnAlignment(.trailing)
                    Text(Fmt.storage(volume.available)).monospacedDigit().fixedSize()
                    Text(Fmt.storage(volume.total)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
            }
        }
        .font(.callout)
    }
}

struct ProcessesPage: View {
    @Environment(MonitorStore.self) private var store
    @Bindable var state: ProcessesViewState

    var body: some View {
        Group {
            if let processes = store.snapshot.processes {
                let query = state.search.trimmingCharacters(in: .whitespaces).lowercased()
                let rows = processes
                    .filter { query.isEmpty || $0.name.lowercased().contains(query) || $0.user.lowercased().contains(query) || String($0.id) == query }
                    .sorted(using: state.sortOrder)
                // Fixed value columns; the name takes the rest of the page column, so nothing moves with the window.
                Table(rows, selection: $state.selection, sortOrder: $state.sortOrder) {
                    TableColumn(String(localized: "column.process", defaultValue: "프로세스"), value: \.name) { Text($0.name).lineLimit(1).truncationMode(.middle).help($0.name) }
                        .width(min: 180)
                    TableColumn("PID", value: \.id) { Text(String($0.id)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing) }
                        .width(66)
                        .alignment(.numeric)
                    TableColumn("사용자", value: \.user) { Text($0.user).lineLimit(1) }
                        .width(110)
                    TableColumn("CPU %", value: \.cpu) { Text(String(format: "%.1f", $0.cpu)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing) }
                        .width(72)
                        .alignment(.numeric)
                    TableColumn("메모리", value: \.memory) { Text(Fmt.bytes($0.memory, fixed: true)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing) }
                        .width(96)
                        .alignment(.numeric)
                    TableColumn("스레드", value: \.threads) { Text(String($0.threads)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing) }
                        .width(64)
                        .alignment(.numeric)
                }
                .tableStyle(.inset(alternatesRowBackgrounds: true))
                .contextMenu(forSelectionType: Int32.self) { ids in
                    let selected = rows.filter { ids.contains($0.id) }
                    if !selected.isEmpty {
                        Button("이름 복사") { copy(selected.map(\.name).joined(separator: "\n")) }
                        Button("PID 복사") { copy(selected.map { String($0.id) }.joined(separator: "\n")) }
                        Button("행 복사") { copy(tsv(selected)) }
                    }
                }
                .onCopyCommand {
                    let selected = rows.filter { state.selection.contains($0.id) }
                    return selected.isEmpty ? [] : [NSItemProvider(object: tsv(selected) as NSString)]
                }
                .pageColumnWidth()
                .searchable(text: $state.search, placement: .toolbar, prompt: "이름, 사용자 또는 PID")
            } else {
                ContentUnavailableView {
                    if store.helperConnected {
                        Label("불러오는 중", systemImage: "hourglass")
                    } else {
                        Label("권한 헬퍼 필요", systemImage: "lock")
                    }
                } actions: {
                    HelperActionButton()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { store.processConsumers += 1 }
        .onDisappear { store.processConsumers -= 1 }
    }

    private func tsv(_ rows: [ProcessSample]) -> String {
        rows.map { [String($0.id), $0.name, $0.user, String(format: "%.1f", $0.cpu), Fmt.bytes($0.memory), String($0.threads)].joined(separator: "\t") }
            .joined(separator: "\n")
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

struct SystemInfoPage: View {
    @Environment(MonitorStore.self) private var store

    var body: some View {
        let info = store.info
        let s = store.snapshot
        let clusters = orderedClusters(info.clusters)
        Form {
            Section("시스템") {
                LabeledContent("모델", value: info.modelName ?? Fmt.dash)
                LabeledContent("모델 식별자", value: info.modelIdentifier)
                if let number = info.modelNumber { LabeledContent("모델 번호", value: number) }
                LabeledContent("운영 체제", value: info.osVersion)
                LabeledContent("커널", value: info.kernelVersion)
                LabeledContent("부팅 시각", value: info.bootTime.formatted(date: .abbreviated, time: .standard))
                LabeledContent("가동 시간", value: Fmt.duration(s.cpu.uptime))
            }
            Section("프로세서") {
                LabeledContent("이름", value: info.chipName)
                LabeledContent("아키텍처", value: info.architecture)
                LabeledContent("코어 / 스레드", value: "\(info.physicalCPUs) / \(info.logicalCPUs)")
                ForEach(clusters) { cluster in
                    LabeledContent(clusterName(cluster, in: clusters),
                                   value: String(localized: "\(cluster.coreIDs.count)개 · \(Fmt.frequency(cluster.minMHz)) – \(Fmt.frequency(cluster.maxMHz)) · \(cluster.frequenciesMHz.count)단계"))
                }
                LabeledContent("캐시 라인", value: "\(info.cacheLineSize) B")
            }
            Section("캐시") {
                ForEach(clusters) { cluster in
                    LabeledContent("\(clusterName(cluster, in: clusters)) L1 명령 / 데이터",
                                   value: String(localized: "\(cacheString(cluster.l1iBytes)) / \(cacheString(cluster.l1dBytes)) (코어당)"))
                    LabeledContent("\(clusterName(cluster, in: clusters)) L2 (공유)", value: cacheString(cluster.l2Bytes))
                }
            }
            Section("명령어 세트 확장 (\(info.isaFeatures.count)개)") {
                Text(info.isaFeatures.joined(separator: ", "))
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }
            Section("그래픽") {
                LabeledContent("GPU", value: info.gpuName ?? Fmt.dash)
                LabeledContent("GPU 코어", value: info.gpuCoreCount.map { String(localized: "\($0)개") } ?? Fmt.dash)
                LabeledContent("클럭 범위", value: String(localized: "\(Fmt.frequency(info.gpuFrequenciesMHz.filter { $0 > 0 }.min())) – \(Fmt.frequency(info.gpuFrequenciesMHz.max())) · \(info.gpuFrequenciesMHz.filter { $0 > 0 }.count)단계"))
                if let metal = info.metal {
                    LabeledContent("Metal 장치", value: metal.name)
                    LabeledContent("지원 패밀리", value: metal.families.joined(separator: ", "))
                    LabeledContent("권장 최대 작업 세트", value: Fmt.bytes(metal.recommendedWorkingSet))
                    LabeledContent("최대 버퍼 크기", value: Fmt.bytes(metal.maxBufferLength))
                    LabeledContent("스레드그룹당 최대 스레드", value: Fmt.count(metal.maxThreadsPerThreadgroup))
                    LabeledContent("하드웨어 레이 트레이싱", value: metal.supportsRaytracing ? String(localized: "지원") : String(localized: "지원 안 함"))
                }
            }
            Section("메모리") {
                LabeledContent("용량", value: Fmt.bytes(info.physicalMemory, decimals: 0))
                LabeledContent("유형", value: info.memoryType ?? Fmt.dash)
                LabeledContent("제조사", value: info.memoryManufacturer ?? Fmt.dash)
                LabeledContent("페이지 크기", value: "\(info.pageSize / 1024) KB")
            }
            if !info.displays.isEmpty {
                Section("디스플레이") {
                    ForEach(info.displays) { display in
                        LabeledContent(display.isMain ? String(localized: "\(display.name) (주 디스플레이)") : display.name, value: display.resolution)
                    }
                }
            }
            Section("저장 장치") {
                ForEach(s.volumes) { v in
                    LabeledContent(v.name, value: "\(Fmt.storage(v.total)) · \(v.format) · \(v.isInternal ? String(localized: "내장") : String(localized: "외장"))")
                }
            }
            Section("팬") {
                if s.fans.isEmpty {
                    Text("팬 없음").foregroundStyle(.secondary)
                } else {
                    ForEach(s.fans) { fan in
                        LabeledContent("팬 \(fan.id + 1)",
                                       value: String(localized: "\(Fmt.rpm(fan.rpm)) · 범위 \(Fmt.rpm(fan.minRPM)) – \(Fmt.rpm(fan.maxRPM)) · \(fan.mode == 1 ? String(localized: "수동") : String(localized: "자동"))"))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .textSelection(.enabled)
        .toolbar {
            ToolbarItem {
                Button { copyReport(info) } label: { Label("정보 복사", systemImage: "doc.on.doc") }
                    .help("정보 복사")
            }
        }
    }

    private func cacheString(_ bytes: Int?) -> String {
        guard let bytes else { return Fmt.dash }
        return bytes >= 1024 * 1024 ? "\(bytes / 1024 / 1024) MB" : "\(bytes / 1024) KB"
    }

    private func copyReport(_ info: StaticSystemInfo) {
        var lines = [
            String(localized: "모델: \(info.modelName ?? "-") (\(info.modelIdentifier))"),
            String(localized: "운영 체제: \(info.osVersion) · \(info.kernelVersion)"),
            String(localized: "프로세서: \(info.chipName) · \(info.architecture) · \(info.physicalCPUs)코어"),
        ]
        for c in orderedClusters(info.clusters) {
            lines.append(String(localized: "  \(clusterName(c, in: info.clusters)): \(c.coreIDs.count)개 · \(Fmt.frequency(c.minMHz)) – \(Fmt.frequency(c.maxMHz)) · L2 \(cacheString(c.l2Bytes))"))
        }
        lines.append("GPU: \(info.gpuName ?? "-") · \(info.gpuCoreCount.map { String(localized: "\($0)코어") } ?? "-")")
        lines.append(String(localized: "메모리: \(Fmt.bytes(info.physicalMemory, decimals: 0)) \(info.memoryType ?? "")"))
        lines.append(String(localized: "명령어 세트: \(info.isaFeatures.joined(separator: ", "))"))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }
}
