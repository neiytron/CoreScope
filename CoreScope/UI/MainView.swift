import SwiftUI
import AppKit

struct MainView: View {
    @Environment(MonitorStore.self) private var store
    @Environment(AppNavigation.self) private var navigation

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<Page?>(get: { navigation.page }, set: { if let page = $0 { navigation.page = page } })) {
                ForEach(sidebarSections, id: \.self) { section in
                    Section(section) {
                        ForEach(Page.allCases.filter { $0.section == section }) { page in
                            SidebarRow(page: page).tag(page)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: Space.sidebarMin, ideal: HelperStatusFooter.idealSidebarWidth, max: 300)
            .safeAreaInset(edge: .bottom, spacing: 0) { HelperStatusFooter() }
        } detail: {
            page
                .frame(minWidth: Space.detailMinWidth, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .navigationTitle(navigation.page.title)
                .navigationSubtitle(PageSubtitle.text(for: navigation.page, store: store))
                .toolbar {
                    if navigation.page.hasHistory {
                        ToolbarItem(placement: .primaryAction) { TimeRangePicker() }
                    }
                }
        }
    }

    /// Section names in page order; Page.section is the display string, so compare it with itself rather than a literal.
    private var sidebarSections: [String] {
        Page.allCases.reduce(into: []) { if !$0.contains($1.section) { $0.append($1.section) } }
    }

    @ViewBuilder
    private var page: some View {
        switch navigation.page {
        case .overview: OverviewPage()
        case .cpu: CPUPage()
        case .gpu: GPUPage()
        case .memory: MemoryPage()
        case .power: PowerPage()
        case .sensors: SensorsPage(state: navigation.sensors)
        case .network: NetworkDiskPage()
        case .processes: ProcessesPage(state: navigation.processes)
        case .system: SystemInfoPage()
        }
    }
}

/// Facts that used to sit in each page's in-content header now live in the window subtitle.
enum PageSubtitle {
    static func text(for page: Page, store: MonitorStore) -> String {
        let s = store.snapshot
        let info = store.info
        switch page {
        case .overview:
            var parts = [info.modelName ?? info.modelIdentifier, info.chipName, String(localized: "가동 \(Fmt.duration(s.cpu.uptime))")]
            if s.thermalPressure != .nominal && s.thermalPressure != .unknown {
                parts.append(String(localized: "열 압력 \(s.thermalPressure.title)"))
            }
            return parts.joined(separator: " · ")
        case .cpu:
            let total = info.cores.count
            let sp = info.cores.filter { $0.kind == .superCore }.count
            let p = info.cores.filter { $0.kind == .performance }.count
            let e = info.cores.filter { $0.kind == .efficiency }.count
            let cores = sp > 0 && p > 0 ? String(localized: "\(total)코어 (슈퍼 \(sp) · 성능 \(p))")
                : sp > 0 ? String(localized: "\(total)코어 (슈퍼 \(sp) · 효율 \(e))")
                : p > 0 ? String(localized: "\(total)코어 (성능 \(p) · 효율 \(e))") : String(localized: "\(total)코어")
            return "\(info.chipName) · \(cores)"
        case .gpu:
            let cores = info.gpuCoreCount.map { String(localized: "\($0)코어") }
            let metal = info.metal?.families.first { $0.hasPrefix("Metal") }
            return [info.gpuName, cores, metal].compactMap { $0 }.joined(separator: " · ")
        case .memory:
            return [Fmt.bytes(info.physicalMemory, decimals: 0), info.memoryType, info.memoryManufacturer]
                .compactMap { $0 }.joined(separator: " · ")
        case .power:
            return String(localized: "전력 센서 \(s.sensors.filter { $0.source == .smc && $0.kind == .power }.count)개")
        case .sensors:
            return String(localized: "센서 \(s.sensors.count)개")
        case .network:
            return [String(localized: "인터페이스 \(s.network.interfaces.count)개"), String(localized: "볼륨 \(s.volumes.count)개")].joined(separator: " · ")
        case .processes:
            guard let processes = s.processes else { return String(localized: "권한 헬퍼 \(store.helperState.title)") }
            let total = processes.reduce(0) { $0 + $1.cpu }
            return String(localized: "프로세스 \(Fmt.count(processes.count))개 · CPU 합계 \(Fmt.percentValue(total))")
        case .system:
            return "\(info.modelName ?? "Mac") · \(info.modelIdentifier)"
        }
    }
}

struct SidebarRow: View {
    @Environment(MonitorStore.self) private var store
    let page: Page

    var body: some View {
        if let value = liveValue {
            Label(page.title, systemImage: page.systemImage)
                .badge(Text(value).monospacedDigit())
        } else {
            Label(page.title, systemImage: page.systemImage)
        }
    }

    private var liveValue: String? {
        let s = store.snapshot
        switch page {
        case .cpu: return Fmt.percent(s.cpu.total.total)
        case .gpu: return Fmt.percent(s.gpu.utilization)
        case .memory: return Fmt.percent(s.memory.usedFraction)
        case .power: return Fmt.watts(s.power.systemTotal, decimals: 1)
        case .sensors: return Fmt.temperature(s.cpu.temperatureAvg)
        case .network: return "↓" + Fmt.rateShort(s.network.rxRate)
        case .processes: return s.processes.map { Fmt.count($0.count) }
        default: return nil
        }
    }
}

/// The app's single, always-visible indicator of the privileged helper.
struct HelperStatusFooter: View {
    @Environment(MonitorStore.self) private var store
    @Environment(AppActions.self) private var actions

    /// 228 pt, or wider when the localized footer label and install button would not fit on one line.
    static let idealSidebarWidth: CGFloat = {
        func width(_ text: String, _ font: NSFont) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up) }
        let label = width(String(localized: "권한 헬퍼"), .preferredFont(forTextStyle: .callout))
        let button = width(String(localized: "헬퍼 설치…"), .systemFont(ofSize: NSFont.systemFontSize(for: .small))) + 20
        // The longest page title beside its icon and live value ("↓000.0 KB/s"), so no title is cut off.
        let titles = Page.allCases.map { width($0.title, .preferredFont(forTextStyle: .body)) }.max() ?? 0
        let badge = width("↓000.0 KB/s", .monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular))
        return max(228, 12 + 6 + 8 + label + 4 + button + 12, 16 + 22 + 8 + titles + 12 + badge + 20)
    }()

    private var dotColor: Color {
        switch store.helperState {
        case .connected: return .green
        case .connecting: return .yellow
        case .notInstalled: return .secondary
        case .unreachable: return .orange
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Circle().fill(dotColor).frame(width: 6, height: 6)
                VStack(alignment: .leading, spacing: 0) {
                    Text("권한 헬퍼").font(.callout)
                    Text(store.helperState.title).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                HelperActionButton()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contextMenu {
                Button("권한 헬퍼 설정…") { actions.openSettings(.helper) }
            }
        }
    }
}
