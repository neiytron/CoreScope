import SwiftUI
import Observation

enum Page: String, CaseIterable, Identifiable, Hashable {
    case overview, cpu, gpu, memory, power, sensors, network, processes, system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return String(localized: "개요")
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return String(localized: "메모리")
        case .power: return String(localized: "전력")
        case .sensors: return String(localized: "센서")
        case .network: return String(localized: "네트워크 · 디스크")
        case .processes: return String(localized: "프로세스")
        case .system: return String(localized: "시스템 정보")
        }
    }

    var systemImage: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .cpu: return "cpu"
        case .gpu: return "square.stack.3d.up"
        case .memory: return "memorychip"
        case .power: return "bolt"
        case .sensors: return "thermometer.medium"
        case .network: return "network"
        case .processes: return "list.bullet.rectangle"
        case .system: return "info.circle"
        }
    }

    var section: String {
        switch self {
        case .processes, .system: return String(localized: "시스템")
        default: return String(localized: "모니터링")
        }
    }

    /// Pages whose charts follow the toolbar's time-range control. (Sensors keeps its own in the inspector.)
    var hasHistory: Bool {
        switch self {
        case .processes, .system, .sensors: return false
        default: return true
        }
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, menubar, train, helper
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return String(localized: "일반")
        case .menubar: return String(localized: "메뉴 막대")
        case .train: return String(localized: "열차")
        case .helper: return String(localized: "권한 헬퍼")
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .menubar: return "menubar.rectangle"
        case .train: return "train.side.front.car"
        case .helper: return "lock.shield"
        }
    }
}

/// UI state of the Sensors page, kept across page switches.
@Observable
final class SensorsViewState {
    var search = ""
    var selection: String? = MetricKey.cpuTempAvg
    var showInspector = true
    var collapsed: Set<String> {
        didSet { UserDefaults.standard.set(Array(collapsed), forKey: "sensorsCollapsed") }
    }
    /// Metric keys pinned to the top of the sensor list, in the order they were added.
    var favorites: [String] {
        didSet { UserDefaults.standard.set(favorites, forKey: "sensorFavorites") }
    }

    func toggleFavorite(_ metricKey: String) {
        if let index = favorites.firstIndex(of: metricKey) {
            favorites.remove(at: index)
        } else {
            favorites.append(metricKey)
        }
    }

    init() {
        favorites = UserDefaults.standard.stringArray(forKey: "sensorFavorites") ?? []
        if let stored = UserDefaults.standard.array(forKey: "sensorsCollapsed") as? [String] {
            collapsed = Set(stored)
        } else {
            // Per-area sensor lists are long; aggregates stay open.
            collapsed = ["cat.cpu.슈퍼 코어 영역 센서", "cat.cpu.성능 코어 영역 센서", "cat.cpu.효율 코어 영역 센서", "cat.gpu.GPU 영역 센서",
                         "cat.soc.SoC 영역 센서", "cat.soc.전원 관리 IC (PMU)", "cat.soc.기타 온도 센서",
                         "cat.board.전압", "cat.board.전류", "cat.cpu.클럭", "cat.cpu.사용률"]
        }
    }
}

/// UI state of the Processes page, kept across page switches.
@Observable
final class ProcessesViewState {
    var search = ""
    var selection = Set<Int32>()
    var sortOrder: [KeyPathComparator<ProcessSample>] {
        didSet {
            guard let first = sortOrder.first else { return }
            UserDefaults.standard.set(ProcessesViewState.name(of: first), forKey: "processSortKey")
            UserDefaults.standard.set(first.order == .forward, forKey: "processSortAscending")
        }
    }

    private static let keys: [(String, KeyPathComparator<ProcessSample>)] = [
        ("cpu", KeyPathComparator(\ProcessSample.cpu)),
        ("memory", KeyPathComparator(\ProcessSample.memory)),
        ("name", KeyPathComparator(\ProcessSample.name)),
        ("pid", KeyPathComparator(\ProcessSample.id)),
        ("user", KeyPathComparator(\ProcessSample.user)),
        ("threads", KeyPathComparator(\ProcessSample.threads)),
    ]

    private static func name(of comparator: KeyPathComparator<ProcessSample>) -> String {
        keys.first { $0.1.keyPath == comparator.keyPath }?.0 ?? "cpu"
    }

    init() {
        let key = UserDefaults.standard.string(forKey: "processSortKey") ?? "cpu"
        let ascending = UserDefaults.standard.object(forKey: "processSortAscending") as? Bool ?? false
        var comparator = ProcessesViewState.keys.first { $0.0 == key }?.1 ?? KeyPathComparator(\ProcessSample.cpu)
        comparator.order = ascending ? .forward : .reverse
        sortOrder = [comparator]
    }
}

@Observable
final class AppNavigation {
    var page: Page { didSet { UserDefaults.standard.set(page.rawValue, forKey: "lastPage") } }
    let sensors = SensorsViewState()
    let processes = ProcessesViewState()

    init() {
        page = Page(rawValue: UserDefaults.standard.string(forKey: "lastPage") ?? "") ?? .overview
    }
}

/// Actions the SwiftUI layer can trigger in the AppKit layer.
@Observable
final class AppActions {
    @ObservationIgnored var installHelperHandler: () -> Void = {}
    @ObservationIgnored var uninstallHelperHandler: () -> Void = {}
    @ObservationIgnored var openMainWindowHandler: (Page?) -> Void = { _ in }
    @ObservationIgnored var openSettingsHandler: (SettingsTab?) -> Void = { _ in }
    @ObservationIgnored var closePopoverHandler: () -> Void = {}
    @ObservationIgnored var relaunchHandler: () -> Void = {}
    var helperBusy = false
    var helperMessage: String?

    func installHelper() { installHelperHandler() }
    func uninstallHelper() { uninstallHelperHandler() }
    func openMainWindow(_ page: Page? = nil) { openMainWindowHandler(page) }
    func openSettings(_ tab: SettingsTab? = nil) { openSettingsHandler(tab) }
    func closePopover() { closePopoverHandler() }
    func relaunch() { relaunchHandler() }
}
