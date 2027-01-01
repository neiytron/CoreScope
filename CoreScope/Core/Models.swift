import Foundation

// MARK: - Topology (static)

enum CoreKind: String, Codable, Hashable, Sendable {
    /// The fastest tier of the M5 family ("Super"); chips without it lead with `performance`.
    case superCore = "super"
    case performance, efficiency, other

    /// Fastest first: the order used everywhere.
    static let displayOrder: [CoreKind] = [.superCore, .performance, .efficiency, .other]

    var letter: String {
        switch self {
        case .superCore: return "S"
        case .performance: return "P"
        case .efficiency: return "E"
        case .other: return "C"
        }
    }

    var displayName: String {
        switch self {
        case .superCore: return String(localized: "슈퍼(S) 코어")
        case .performance: return String(localized: "성능(P) 코어")
        case .efficiency: return String(localized: "효율(E) 코어")
        case .other: return String(localized: "코어")
        }
    }
}

struct CoreTopology: Identifiable, Hashable, Sendable {
    let id: Int          // logical CPU id (host_processor_info order)
    let kind: CoreKind
    let clusterID: Int
}

struct ClusterTopology: Identifiable, Hashable, Sendable {
    let id: String       // "S0", "P0", "P1", "E0" ...
    let kind: CoreKind
    let clusterID: Int
    let coreIDs: [Int]
    /// IOReport's name for the cluster's tier: "PCPU", "MCPU" or "ECPU". Hardware letters differ from the marketing
    /// names on chips with Super cores: there "P" is the Super tier and "M" the Performance tier.
    var channelPrefix: String?
    /// Energy Model channel that covers exactly this cluster; nil when its power cannot be told from its siblings'.
    var energyChannel: String?
    /// DVFS operating points in MHz, in hardware state order.
    var frequenciesMHz: [Double]
    var l1iBytes: Int?
    var l1dBytes: Int?
    var l2Bytes: Int?

    var name: String {
        switch kind {
        case .superCore: return id == "S0" ? String(localized: "S-클러스터") : String(localized: "S-클러스터 \(String(id.dropFirst()))")
        case .performance: return id == "P0" ? String(localized: "P-클러스터") : String(localized: "P-클러스터 \(String(id.dropFirst()))")
        case .efficiency: return id == "E0" ? String(localized: "E-클러스터") : String(localized: "E-클러스터 \(String(id.dropFirst()))")
        case .other: return String(localized: "클러스터 \(id)")
        }
    }

    var minMHz: Double? { frequenciesMHz.filter { $0 > 0 }.min() }
    var maxMHz: Double? { frequenciesMHz.max() }
}

// MARK: - Samples (per tick)

struct CoreLoad: Sendable {
    var user: Double = 0
    var system: Double = 0
    var nice: Double = 0
    var idle: Double = 1
    var total: Double { min(1, max(0, user + system + nice)) }
    static let zero = CoreLoad()
}

struct FrequencyReading: Sendable {
    /// Average frequency while active (MHz); nil when the domain was idle for the whole interval.
    var mhz: Double?
    /// Fraction of the interval the domain was active (not idle/off).
    var activeResidency: Double
    /// Fraction of active time spent in each DVFS state (same order as the frequency table).
    var stateFractions: [Double]
}

struct CoreSample: Identifiable, Sendable {
    let id: Int
    let kind: CoreKind
    var load: CoreLoad
    var frequency: FrequencyReading?
}

struct ClusterSample: Identifiable, Sendable {
    let id: String
    let kind: CoreKind
    let name: String
    var usage: Double
    var frequency: FrequencyReading?
    var power: Double?
    var temperatureAvg: Double?
    var temperatureMax: Double?
}

struct CPUSample: Sendable {
    var total = CoreLoad.zero
    var cores: [CoreSample] = []
    var clusters: [ClusterSample] = []
    var loadAverage: [Double] = [0, 0, 0]
    var processCount = 0
    var threadCount = 0
    var uptime: TimeInterval = 0
    var temperatureAvg: Double?
    var temperatureMax: Double?
    var power: Double?
}

struct GPUSample: Sendable {
    var utilization: Double?
    var renderer: Double?
    var tiler: Double?
    var frequency: FrequencyReading?
    var power: Double?
    var temperatureAvg: Double?
    var temperatureMax: Double?
    var memoryInUse: UInt64?
    var memoryAllocated: UInt64?
}

struct MemorySample: Sendable {
    var total: UInt64 = 0
    var used: UInt64 = 0
    var app: UInt64 = 0
    var wired: UInt64 = 0
    var compressed: UInt64 = 0
    var cached: UInt64 = 0
    var free: UInt64 = 0
    var swapTotal: UInt64 = 0
    var swapUsed: UInt64 = 0
    /// 1 normal, 2 warning, 4 critical (kern.memorystatus_vm_pressure_level).
    var pressureLevel: Int = 1
    /// kern.memorystatus_level: percentage of memory available before pressure.
    var availablePercent: Double?
    var pageInsPerSec: Double = 0
    var pageOutsPerSec: Double = 0
    var swapInsPerSec: Double = 0
    var swapOutsPerSec: Double = 0
    var compressionsPerSec: Double = 0
    var decompressionsPerSec: Double = 0

    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

enum SensorKind: String, Sendable, CaseIterable {
    case temperature, power, voltage, current, fan

    var unit: String {
        switch self {
        case .temperature: return "°C"
        case .power: return "W"
        case .voltage: return "V"
        case .current: return "A"
        case .fan: return "RPM"
        }
    }

    var title: String {
        switch self {
        case .temperature: return String(localized: "온도")
        case .power: return String(localized: "전력")
        case .voltage: return String(localized: "전압")
        case .current: return String(localized: "전류")
        case .fan: return String(localized: "팬")
        }
    }
}

enum SensorSource: String, Sendable {
    case smc = "SMC"
    case hid = "HID"
}

enum SensorGroup: String, Sendable, CaseIterable {
    case cpu, cpuSuper, cpuPerformance, cpuEfficiency, gpu, soc, memory, storage, wireless, battery, pmu, mainboard, other

    /// Every group that measures CPU cores.
    static let cpuGroups: Set<SensorGroup> = [.cpu, .cpuSuper, .cpuPerformance, .cpuEfficiency]

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .cpuSuper: return String(localized: "CPU 슈퍼(S) 코어 영역")
        case .cpuPerformance: return String(localized: "CPU 성능(P) 코어 영역")
        case .cpuEfficiency: return String(localized: "CPU 효율(E) 코어 영역")
        case .gpu: return "GPU"
        case .soc: return "SoC"
        case .memory: return String(localized: "메모리")
        case .storage: return String(localized: "저장 장치 (SSD)")
        case .wireless: return String(localized: "무선 (Wi-Fi/Bluetooth)")
        case .battery: return String(localized: "배터리")
        case .pmu: return String(localized: "전원 관리 IC (PMU)")
        case .mainboard: return String(localized: "메인보드 / 전원부")
        case .other: return String(localized: "기타 센서")
        }
    }
}

struct SensorReading: Identifiable, Sendable {
    let id: String        // "smc.Tp01", "hid.PMU tdie1"
    let source: SensorSource
    let key: String
    let name: String
    let group: SensorGroup
    let kind: SensorKind
    var value: Double
}

struct FanSample: Identifiable, Sendable {
    let id: Int
    var rpm: Double?
    var minRPM: Double?
    var maxRPM: Double?
    var targetRPM: Double?
    var mode: Int?

    var fraction: Double? {
        guard let rpm, let maxRPM, maxRPM > 0 else { return nil }
        return min(1, max(0, rpm / maxRPM))
    }
}

enum PowerDataSource: Sendable, Equatable {
    case helper(String)   // "ioreport" / "powermetrics" (the app adds the Energy Model channels in step with it)
    case unavailable

    var label: String {
        switch self {
        case .helper(let mode): return mode == "powermetrics" ? "powermetrics · IOReport" : "IOReport"
        case .unavailable: return String(localized: "권한 헬퍼 필요")
        }
    }

    var isAvailable: Bool { self != .unavailable }
}

struct PowerComponent: Identifiable, Sendable {
    var id: String { name }
    let name: String
    let watts: Double
}

struct PowerSample: Sendable {
    var systemTotal: Double?      // SMC PSTR
    var dcIn: Double?             // SMC PDTR
    var battery: Double?          // SMC PPBR
    var cpu: Double?
    var gpu: Double?
    var ane: Double?
    var dram: Double?
    var package: Double?
    /// Watts of each CPU cluster that has its own Energy Model channel, by cluster id.
    var clusters: [String: Double] = [:]
    /// Watts of all clusters of one kind together.
    var coreKinds: [CoreKind: Double] = [:]
    var components: [PowerComponent] = []
    var source: PowerDataSource = .unavailable
    /// CPU, cluster, ANE and DRAM figures come from Energy Model channels (the helper's ioreport mode, or a read in
    /// step with its powermetrics sample); otherwise CPU and ANE are powermetrics' own figures.
    var energyModel = false
    /// The GPU figure is powermetrics' own rather than the "GPU Energy" counter.
    var gpuFromPowermetrics = false
}

struct NetworkInterfaceSample: Identifiable, Sendable {
    let id: String
    var displayName: String
    var rxRate: Double
    var txRate: Double
    var rxTotal: UInt64
    var txTotal: UInt64
    var addresses: [String]
    var isUp: Bool
}

struct NetworkSample: Sendable {
    var rxRate: Double = 0
    var txRate: Double = 0
    var interfaces: [NetworkInterfaceSample] = []
}

struct DiskSample: Sendable {
    var readRate: Double = 0
    var writeRate: Double = 0
    var readOpsRate: Double = 0
    var writeOpsRate: Double = 0
}

struct VolumeInfo: Identifiable, Sendable {
    var id: String { path }
    let path: String
    let name: String
    let total: Int64
    let available: Int64
    let isInternal: Bool
    let isRoot: Bool
    let format: String

    var usedFraction: Double { total > 0 ? Double(total - available) / Double(total) : 0 }
}

struct BatterySample: Sendable {
    var percent: Double
    var isCharging: Bool
    var externalConnected: Bool
    var fullyCharged: Bool
    var cycleCount: Int?
    var designCapacity: Int?
    var maxCapacity: Int?
    var currentCapacity: Int?
    var temperature: Double?
    var voltage: Double?
    var amperage: Double?
    var timeRemaining: Int?
    var adapterWatts: Int?
    var adapterName: String?

    var health: Double? {
        guard let designCapacity, let maxCapacity, designCapacity > 0 else { return nil }
        return Double(maxCapacity) / Double(designCapacity)
    }
    var power: Double? {
        guard let voltage, let amperage else { return nil }
        return voltage * amperage
    }
}

struct ProcessSample: Identifiable, Sendable {
    let id: Int32
    var name: String
    var user: String
    var cpu: Double
    var memory: UInt64
    var threads: Int32
}

enum ThermalPressure: Int, Sendable {
    case nominal = 0, moderate, heavy, trapping, sleeping
    case unknown = -1

    var title: String {
        switch self {
        case .nominal: return String(localized: "정상")
        case .moderate: return String(localized: "thermalPressure.moderate", defaultValue: "보통")
        case .heavy: return String(localized: "높음")
        case .trapping: return String(localized: "매우 높음")
        case .sleeping: return String(localized: "위험")
        case .unknown: return String(localized: "알 수 없음")
        }
    }
}

struct Snapshot: Sendable {
    var timestamp = Date()
    var interval: Double = 1
    var cpu = CPUSample()
    var gpu = GPUSample()
    var memory = MemorySample()
    var sensors: [SensorReading] = []
    var fans: [FanSample] = []
    var power = PowerSample()
    var network = NetworkSample()
    var disk = DiskSample()
    var volumes: [VolumeInfo] = []
    var battery: BatterySample?
    var processes: [ProcessSample]?
    var thermalPressure: ThermalPressure = .unknown
    /// Flattened metric values appended to history each tick (see `MetricKey`).
    var metrics: [String: Double] = [:]

    static let empty = Snapshot()
}

/// Keys of the flattened metrics stored in history.
enum MetricKey {
    static let cpuTotal = "cpu.total"
    static let cpuUser = "cpu.user"
    static let cpuSystem = "cpu.system"
    static func core(_ id: Int) -> String { "cpu.core.\(id)" }
    static func coreFreq(_ id: Int) -> String { "cpu.core.\(id).freq" }
    static func clusterUsage(_ id: String) -> String { "cpu.cluster.\(id).usage" }
    static func clusterFreq(_ id: String) -> String { "cpu.cluster.\(id).freq" }
    static func clusterPower(_ id: String) -> String { "cpu.cluster.\(id).power" }
    /// All cores of one kind together: the sensors do not tell several clusters of a kind apart.
    static func kindTemp(_ kind: CoreKind) -> String { "cpu.cluster.\(kind.letter)0.temp" }
    static let cpuTempAvg = "cpu.temp.avg"
    static let cpuTempMax = "cpu.temp.max"
    static let cpuPower = "cpu.power"
    static let gpuUtil = "gpu.util"
    static let gpuRenderer = "gpu.renderer"
    static let gpuTiler = "gpu.tiler"
    static let gpuFreq = "gpu.freq"
    static let gpuTempAvg = "gpu.temp.avg"
    static let gpuTempMax = "gpu.temp.max"
    static let gpuPower = "gpu.power"
    static let gpuMemory = "gpu.memory"
    static let memUsedPct = "mem.used.pct"
    static let memUsed = "mem.used"
    static let memApp = "mem.app"
    static let memWired = "mem.wired"
    static let memCompressed = "mem.compressed"
    static let memCached = "mem.cached"
    static let memAvailablePct = "mem.available.pct"
    static let memPressurePct = "mem.pressure.pct"
    static let swapUsed = "mem.swap"
    static let powerSystem = "power.system"
    static let powerDCIn = "power.dcin"
    static let powerBattery = "power.battery"
    static let powerPackage = "power.package"
    static let powerANE = "power.ane"
    static let powerDRAM = "power.dram"
    static func fan(_ id: Int) -> String { "fan.\(id)" }
    static let netRx = "net.rx"
    static let netTx = "net.tx"
    static let diskRead = "disk.read"
    static let diskWrite = "disk.write"
    static let batteryPercent = "battery.percent"
    static func sensor(_ id: String) -> String { "sensor.\(id)" }
}
