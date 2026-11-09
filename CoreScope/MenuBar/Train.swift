import AppKit

/// The quantity the menu bar train follows: the busier or hotter it gets, the faster the train runs.
enum TrainMetric: String, Codable, CaseIterable, Identifiable {
    case cpuUsage, gpuUsage, memoryUsage, memoryPressure
    case cpuTemp, cpuTempMax, gpuTemp
    case systemPower, packagePower, cpuPower, gpuPower
    case fanSpeed

    var id: String { rawValue }

    enum Unit { case percent, temperature, watts, rpm }

    var unit: Unit {
        switch self {
        case .cpuUsage, .gpuUsage, .memoryUsage, .memoryPressure: return .percent
        case .cpuTemp, .cpuTempMax, .gpuTemp: return .temperature
        case .systemPower, .packagePower, .cpuPower, .gpuPower: return .watts
        case .fanSpeed: return .rpm
        }
    }

    /// Same names as the menu bar items.
    var title: String { MenuBarMetric(rawValue: rawValue)?.title ?? rawValue }

    /// The value now, in natural units: percent 0–100, °C, W or RPM. Nil while it is not measured (no helper, no fan).
    func value(in s: Snapshot) -> Double? {
        switch self {
        case .cpuUsage: return s.cpu.total.total * 100
        case .gpuUsage: return s.gpu.utilization.map { $0 * 100 }
        case .memoryUsage: return s.memory.usedFraction * 100
        case .memoryPressure: return s.memory.availablePercent.map { 100 - $0 }
        case .cpuTemp: return s.cpu.temperatureAvg
        case .cpuTempMax: return s.cpu.temperatureMax
        case .gpuTemp: return s.gpu.temperatureAvg
        case .systemPower: return s.power.systemTotal
        case .packagePower: return s.power.package
        case .cpuPower: return s.power.cpu
        case .gpuPower: return s.power.gpu
        case .fanSpeed: return s.fans.compactMap(\.rpm).max()
        }
    }

    /// The value as shown in or beside the train.
    func text(_ value: Double?) -> String {
        guard let value, value.isFinite else { return Fmt.dash }
        switch unit {
        case .percent: return String(format: "%.0f%%", value)
        case .temperature: return Fmt.temperatureCompact(value)
        case .watts: return Fmt.powerCompact(value)
        case .rpm: return String(format: "%.0f", value)
        }
    }

    /// Unit written after a threshold in the speed rules, in the current temperature unit.
    var unitSymbol: String {
        switch unit {
        case .percent: return "%"
        case .temperature: return Fmt.temperatureUnit.symbol
        case .watts: return "W"
        case .rpm: return "RPM"
        }
    }

    /// Thresholds can be set within this range (°C for temperatures).
    var range: ClosedRange<Double> {
        switch unit {
        case .percent: return 0...100
        case .temperature: return 0...120
        case .watts: return 0...300
        case .rpm: return 0...10_000
        }
    }

    var accent: NSColor {
        switch self {
        case .cpuUsage, .cpuPower: return MetricColor.cpu.ns
        case .gpuUsage, .gpuPower: return MetricColor.gpu.ns
        case .memoryUsage, .memoryPressure: return MetricColor.memoryApp.ns
        case .cpuTemp, .cpuTempMax, .gpuTemp: return .systemOrange
        case .systemPower, .packagePower: return .systemOrange
        case .fanSpeed: return MetricColor.fan.ns
        }
    }

    /// A gentle start: the train never quite stops, and reaches 320 km/h near the top of the usual range.
    var defaultRules: TrainRules {
        // Fixed identities: the defaults are rebuilt on every read until the first edit stores them.
        func id(_ i: Int) -> UUID { UUID(uuidString: String(format: "7A1D0000-0000-0000-0000-%012d", i))! }
        func steps(_ pairs: [(Double, Double)]) -> [SpeedStep] {
            pairs.enumerated().map { SpeedStep(id: id($0.offset), value: $0.element.0, speed: $0.element.1) }
        }
        switch unit {
        case .percent:
            return TrainRules(steps: steps([(0, 40), (15, 110), (35, 180), (60, 260), (85, 320)]),
                              low: SpeedStep(id: id(100), value: 0, speed: 30), high: SpeedStep(id: id(101), value: 100, speed: 320))
        case .temperature:
            return TrainRules(steps: steps([(0, 40), (50, 110), (65, 200), (80, 280), (95, 320)]),
                              low: SpeedStep(id: id(100), value: 40, speed: 30), high: SpeedStep(id: id(101), value: 100, speed: 320))
        case .watts:
            return TrainRules(steps: steps([(0, 40), (5, 110), (15, 200), (30, 280), (60, 320)]),
                              low: SpeedStep(id: id(100), value: 0, speed: 30), high: SpeedStep(id: id(101), value: 60, speed: 320))
        case .rpm:
            return TrainRules(steps: steps([(0, 0), (1500, 110), (3000, 220), (4500, 320)]),
                              low: SpeedStep(id: id(100), value: 1000, speed: 0), high: SpeedStep(id: id(101), value: 6000, speed: 320))
        }
    }
}

/// From `value` upwards (steps), or one end of the line (continuous): the train runs at `speed` km/h.
struct SpeedStep: Codable, Equatable, Identifiable {
    var id = UUID()
    var value: Double
    var speed: Double

    static let speedRange: ClosedRange<Double> = 0...400
}

struct TrainRules: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable, Identifiable {
        case steps, linear
        var id: String { rawValue }
        var title: String { self == .steps ? String(localized: "구간별") : String(localized: "연속") }
    }

    var mode: Mode = .steps
    var steps: [SpeedStep]
    var low: SpeedStep
    var high: SpeedStep

    /// km/h for a value. Steps: the step with the highest threshold at or below the value; below every threshold the
    /// train stands still. Continuous: a straight line from `low` to `high`, flat beyond them. No value: stands still.
    func speed(for value: Double?) -> Double {
        guard let value, value.isFinite else { return 0 }
        let speed: Double
        switch mode {
        case .steps:
            speed = steps.filter { $0.value <= value }.max { $0.value < $1.value }?.speed ?? 0
        case .linear:
            let (a, b) = low.value <= high.value ? (low, high) : (high, low)
            if value <= a.value || b.value == a.value {
                speed = value <= a.value ? a.speed : b.speed
            } else if value >= b.value {
                speed = b.speed
            } else {
                speed = a.speed + (b.speed - a.speed) * (value - a.value) / (b.value - a.value)
            }
        }
        return min(SpeedStep.speedRange.upperBound, max(0, speed))
    }

    /// The highest speed these rules can reach (the scale of the speed colour).
    var topSpeed: Double {
        max(1, mode == .steps ? steps.map(\.speed).max() ?? 1 : max(low.speed, high.speed))
    }
}

/// Everything about the menu bar train. It is its own status item, beside (not part of) the other menu bar items.
struct TrainSettings: Codable, Equatable {
    enum Style: String, Codable, CaseIterable, Identifiable {
        case shinkansen, local
        var id: String { rawValue }
        var title: String { self == .shinkansen ? String(localized: "신칸센") : String(localized: "보통열차") }
    }

    /// Train stays in place and the track, poles and speed lines rush past; or the train itself crosses the item.
    enum Motion: String, Codable, CaseIterable, Identifiable {
        case scenery, train
        var id: String { rawValue }
        var title: String { self == .scenery ? String(localized: "배경이 움직임") : String(localized: "열차가 지나감") }
    }

    enum Direction: String, Codable, CaseIterable, Identifiable {
        case left, right
        var id: String { rawValue }
        var title: String { self == .left ? String(localized: "왼쪽") : String(localized: "오른쪽") }
    }

    enum ColorMode: String, Codable, CaseIterable, Identifiable {
        case monochrome, speed, metric
        var id: String { rawValue }
        var title: String {
            switch self {
            case .monochrome: return String(localized: "단색")
            case .speed: return String(localized: "속도에 따라")
            case .metric: return String(localized: "항목 색")
            }
        }
    }

    enum ValuePlacement: String, Codable, CaseIterable, Identifiable {
        case none, inside, beside
        var id: String { rawValue }
        var title: String {
            switch self {
            case .none: return String(localized: "없음")
            case .inside: return String(localized: "열차 안")
            case .beside: return String(localized: "열차 옆")
            }
        }
    }

    enum ValueContent: String, Codable, CaseIterable, Identifiable {
        case metric, speed
        var id: String { rawValue }
        var title: String { self == .metric ? String(localized: "측정값") : String(localized: "속도") }
    }

    var isEnabled = false
    var metric: TrainMetric = .cpuUsage
    var style: Style = .shinkansen
    /// Rules per metric (by raw value), so switching metrics keeps each one's thresholds.
    var rules: [String: TrainRules] = [:]
    var motion: Motion = .scenery
    var direction: Direction = .left
    var showTrack = true
    var showPoles = false
    var showSpeedLines = true
    var colorMode: ColorMode = .monochrome
    var valuePlacement: ValuePlacement = .none
    var valueContent: ValueContent = .metric
    /// Speed changes are eased (accelerating and braking) instead of jumping.
    var smooth = true
    /// Width of the run in "train crosses the item" motion.
    var stageWidth: Double = 72

    static let stageWidthRange: ClosedRange<Double> = 48...160

    var currentRules: TrainRules {
        get { rules[metric.rawValue] ?? metric.defaultRules }
        set { rules[metric.rawValue] = newValue }
    }

    init() {}

    // Every field is optional when decoding, so settings saved by an older version keep what they have.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TrainSettings()
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? d.isEnabled
        metric = (try? c.decodeIfPresent(TrainMetric.self, forKey: .metric)) ?? d.metric
        style = (try? c.decodeIfPresent(Style.self, forKey: .style)) ?? d.style
        rules = (try? c.decodeIfPresent([String: TrainRules].self, forKey: .rules)) ?? d.rules
        motion = (try? c.decodeIfPresent(Motion.self, forKey: .motion)) ?? d.motion
        direction = (try? c.decodeIfPresent(Direction.self, forKey: .direction)) ?? d.direction
        showTrack = try c.decodeIfPresent(Bool.self, forKey: .showTrack) ?? d.showTrack
        showPoles = try c.decodeIfPresent(Bool.self, forKey: .showPoles) ?? d.showPoles
        showSpeedLines = try c.decodeIfPresent(Bool.self, forKey: .showSpeedLines) ?? d.showSpeedLines
        colorMode = (try? c.decodeIfPresent(ColorMode.self, forKey: .colorMode)) ?? d.colorMode
        valuePlacement = (try? c.decodeIfPresent(ValuePlacement.self, forKey: .valuePlacement)) ?? d.valuePlacement
        valueContent = (try? c.decodeIfPresent(ValueContent.self, forKey: .valueContent)) ?? d.valueContent
        smooth = try c.decodeIfPresent(Bool.self, forKey: .smooth) ?? d.smooth
        stageWidth = min(Self.stageWidthRange.upperBound, max(Self.stageWidthRange.lowerBound,
                                                              try c.decodeIfPresent(Double.self, forKey: .stageWidth) ?? d.stageWidth))
    }

    /// km/h → points per second on screen: 320 km/h crosses about 130 pt a second.
    static let pointsPerKmh: CGFloat = 0.4
}
