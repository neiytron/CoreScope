import Foundation

enum MenuBarMetric: String, Codable, CaseIterable, Identifiable {
    case cpuUsage, cpuCores, cpuTemp, cpuTempMax, cpuPower, cpuFreqS, cpuFreqP, cpuFreqE
    case gpuUsage, gpuTemp, gpuPower, gpuFreq
    case memoryUsage, memoryUsed, memoryPressure, swapUsed
    case systemPower, packagePower, fanSpeed
    case networkDown, networkUp, network
    case diskRead, diskWrite, disk
    case battery, sensor

    var id: String { rawValue }

    /// The kind of cores a cluster clock belongs to.
    var coreKind: CoreKind? {
        switch self {
        case .cpuFreqS: return .superCore
        case .cpuFreqP: return .performance
        case .cpuFreqE: return .efficiency
        default: return nil
        }
    }

    /// Metrics this Mac can show: no clocks of cores its chip does not have.
    static func available(on info: StaticSystemInfo) -> [MenuBarMetric] {
        allCases.filter { $0.coreKind.map(info.coreKinds.contains) ?? true }
    }

    var title: String {
        switch self {
        case .cpuUsage: return String(localized: "CPU 사용률")
        case .cpuCores: return String(localized: "CPU 코어별 사용률")
        case .cpuTemp: return String(localized: "CPU 온도 (평균)")
        case .cpuTempMax: return String(localized: "CPU 온도 (최고)")
        case .cpuPower: return String(localized: "CPU 전력")
        case .cpuFreqS: return String(localized: "S-클러스터 클럭")
        case .cpuFreqP: return String(localized: "P-클러스터 클럭")
        case .cpuFreqE: return String(localized: "E-클러스터 클럭")
        case .gpuUsage: return String(localized: "GPU 사용률")
        case .gpuTemp: return String(localized: "GPU 온도")
        case .gpuPower: return String(localized: "GPU 전력")
        case .gpuFreq: return String(localized: "GPU 클럭")
        case .memoryUsage: return String(localized: "메모리 사용률")
        case .memoryUsed: return String(localized: "메모리 사용량")
        case .memoryPressure: return String(localized: "메모리 압력")
        case .swapUsed: return String(localized: "스왑 사용량")
        case .systemPower: return String(localized: "시스템 전체 전력")
        case .packagePower: return String(localized: "SoC 패키지 전력")
        case .fanSpeed: return String(localized: "팬 속도")
        case .networkDown: return String(localized: "네트워크 수신")
        case .networkUp: return String(localized: "네트워크 송신")
        case .network: return String(localized: "네트워크 (송·수신)")
        case .diskRead: return String(localized: "디스크 읽기")
        case .diskWrite: return String(localized: "디스크 쓰기")
        case .disk: return String(localized: "디스크 (읽기·쓰기)")
        case .battery: return String(localized: "배터리")
        case .sensor: return String(localized: "개별 센서")
        }
    }

    var category: String {
        switch self {
        case .cpuUsage, .cpuCores, .cpuTemp, .cpuTempMax, .cpuPower, .cpuFreqS, .cpuFreqP, .cpuFreqE: return "CPU"
        case .gpuUsage, .gpuTemp, .gpuPower, .gpuFreq: return "GPU"
        case .memoryUsage, .memoryUsed, .memoryPressure, .swapUsed: return String(localized: "메모리")
        case .systemPower, .packagePower, .fanSpeed, .battery, .sensor: return String(localized: "전력 · 센서")
        case .networkDown, .networkUp, .network, .diskRead, .diskWrite, .disk: return String(localized: "네트워크 · 디스크")
        }
    }

    static var categories: [String] {
        ["CPU", "GPU", String(localized: "메모리"), String(localized: "전력 · 센서"), String(localized: "네트워크 · 디스크")]
    }

    /// Device nouns; the unit stays on the value ("CPU 23%", "TEMP 54°", "PWR 7.3W").
    var defaultLabel: String {
        switch self {
        case .cpuUsage, .cpuCores, .cpuPower: return "CPU"
        case .cpuTemp: return "TEMP"
        case .cpuTempMax: return "TMAX"
        case .cpuFreqS: return "S-CPU"
        case .cpuFreqP: return "P-CPU"
        case .cpuFreqE: return "E-CPU"
        case .gpuUsage, .gpuTemp, .gpuPower, .gpuFreq: return "GPU"
        case .memoryUsage, .memoryUsed, .memoryPressure: return "MEM"
        case .swapUsed: return "SWAP"
        case .systemPower: return "PWR"
        case .packagePower: return "SOC"
        case .fanSpeed: return "FAN"
        case .networkDown, .networkUp, .network: return "NET"
        case .diskRead, .diskWrite, .disk: return "DISK"
        case .battery: return "BAT"
        case .sensor: return "SENSOR"
        }
    }

    var symbol: String {
        switch self {
        case .cpuUsage, .cpuCores, .cpuFreqS, .cpuFreqP, .cpuFreqE: return "cpu"
        case .cpuTemp, .cpuTempMax, .gpuTemp, .sensor: return "thermometer.medium"
        case .cpuPower, .gpuPower, .systemPower, .packagePower: return "bolt.fill"
        case .gpuUsage, .gpuFreq: return "square.stack.3d.up.fill"
        case .memoryUsage, .memoryUsed, .memoryPressure, .swapUsed: return "memorychip"
        case .fanSpeed: return "fan"
        case .networkDown: return "arrow.down"
        case .networkUp: return "arrow.up"
        case .network: return "network"
        case .diskRead, .diskWrite, .disk: return "internaldrive"
        case .battery: return "battery.75percent"
        }
    }

    /// Two-line rendering (↑/↓) for combined throughput metrics.
    var isDual: Bool { self == .network || self == .disk }

    var supportedStyles: [MenuBarStyle] {
        switch self {
        case .cpuCores: return [.bar]
        case .network, .disk: return [.text, .graph]
        default: return MenuBarStyle.allCases
        }
    }

    var defaultStyle: MenuBarStyle { self == .cpuCores ? .bar : .text }
}

enum MenuBarStyle: String, Codable, CaseIterable, Identifiable {
    case text, graph, bar, ring
    var id: String { rawValue }
    var title: String {
        switch self {
        case .text: return String(localized: "텍스트")
        case .graph: return String(localized: "그래프")
        case .bar: return String(localized: "막대")
        case .ring: return String(localized: "원형")
        }
    }
}

enum MenuBarLabelMode: String, Codable, CaseIterable, Identifiable {
    case none, inline, stacked, icon
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return String(localized: "없음")
        case .inline: return String(localized: "앞에")
        case .stacked: return String(localized: "위에")
        case .icon: return String(localized: "아이콘")
        }
    }
}

enum MenuBarColorMode: String, Codable, CaseIterable, Identifiable {
    case monochrome, accent, threshold
    var id: String { rawValue }
    var title: String {
        switch self {
        case .monochrome: return String(localized: "단색")
        case .accent: return String(localized: "항목 색")
        case .threshold: return String(localized: "값에 따라")
        }
    }
}

struct MenuBarItemConfig: Codable, Identifiable, Equatable {
    var id = UUID()
    var metric: MenuBarMetric
    var sensorID: String?
    var sensorName: String?
    var style: MenuBarStyle
    var labelMode: MenuBarLabelMode
    var customLabel: String?
    var colorMode: MenuBarColorMode
    var showValue: Bool
    var graphWidth: Double
    var isEnabled: Bool

    init(metric: MenuBarMetric, style: MenuBarStyle? = nil, labelMode: MenuBarLabelMode = .stacked,
         colorMode: MenuBarColorMode = .monochrome, showValue: Bool = true, graphWidth: Double = 34,
         isEnabled: Bool = true, sensorID: String? = nil, sensorName: String? = nil) {
        self.metric = metric
        self.style = style ?? metric.defaultStyle
        self.labelMode = labelMode
        self.colorMode = colorMode
        self.showValue = showValue
        self.graphWidth = graphWidth
        self.isEnabled = isEnabled
        self.sensorID = sensorID
        self.sensorName = sensorName
    }

    var label: String {
        if let customLabel, !customLabel.trimmingCharacters(in: .whitespaces).isEmpty { return customLabel }
        if metric == .sensor, let sensorID {
            return sensorID.hasPrefix("smc.") ? String(sensorID.dropFirst(4)) : "HID"
        }
        return metric.defaultLabel
    }

    /// `liveName`: the sensor's name as it is read now, in the current language; the name saved when the item was
    /// added is only the fallback for a sensor that is not present.
    func displayTitle(liveName: String? = nil) -> String {
        if metric == .sensor {
            let name = liveName ?? sensorName ?? sensorID ?? String(localized: "선택 안 됨")
            return String(localized: "센서: \(name)")
        }
        return metric.title
    }

    static let defaults: [MenuBarItemConfig] = [
        MenuBarItemConfig(metric: .cpuUsage, style: .graph, labelMode: .stacked),
        MenuBarItemConfig(metric: .cpuTemp, labelMode: .stacked),
        MenuBarItemConfig(metric: .gpuUsage, labelMode: .stacked),
        MenuBarItemConfig(metric: .memoryUsage, labelMode: .stacked),
        MenuBarItemConfig(metric: .systemPower, labelMode: .stacked),
        MenuBarItemConfig(metric: .network, labelMode: .none, isEnabled: false),
    ]
}
