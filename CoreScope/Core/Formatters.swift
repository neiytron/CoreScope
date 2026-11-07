import Foundation

enum TemperatureUnit: String, CaseIterable, Codable, Identifiable {
    case celsius, fahrenheit
    var id: String { rawValue }
    var symbol: String { self == .celsius ? "°C" : "°F" }
    var title: String { self == .celsius ? String(localized: "섭씨 (°C)") : String(localized: "화씨 (°F)") }
}

/// One formatting rule per quantity, used by every surface.
/// Window and popover always show units; the `compact` variants exist only for the menu bar.
enum Fmt {
    nonisolated(unsafe) static var temperatureUnit: TemperatureUnit = .celsius

    static let dash = "–"

    // MARK: Percent

    static func percent(_ fraction: Double?, decimals: Int = 0) -> String {
        guard let fraction, fraction.isFinite else { return dash }
        return String(format: "%.\(decimals)f%%", fraction * 100)
    }

    static func percentValue(_ value: Double?, decimals: Int = 0) -> String {
        guard let value, value.isFinite else { return dash }
        return String(format: "%.\(decimals)f%%", value)
    }

    // MARK: Temperature

    static func convertTemperature(_ celsius: Double) -> Double {
        temperatureUnit == .celsius ? celsius : celsius * 9 / 5 + 32
    }

    static func celsius(fromDisplay value: Double) -> Double {
        temperatureUnit == .celsius ? value : (value - 32) * 5 / 9
    }

    /// Summaries: "52°C". Sensor tables (`precise`): "52.3°C".
    static func temperature(_ celsius: Double?, precise: Bool = false) -> String {
        guard let celsius, celsius.isFinite else { return dash }
        return String(format: precise ? "%.1f%@" : "%.0f%@", convertTemperature(celsius), temperatureUnit.symbol)
    }

    /// Menu bar: "52°".
    static func temperatureCompact(_ celsius: Double?) -> String {
        guard let celsius, celsius.isFinite else { return dash }
        return String(format: "%.0f°", convertTemperature(celsius))
    }

    // MARK: Frequency

    static func frequency(_ mhz: Double?) -> String {
        guard let mhz, mhz.isFinite, mhz > 0 else { return dash }
        return mhz >= 1000 ? String(format: "%.2f GHz", mhz / 1000) : String(format: "%.0f MHz", mhz)
    }

    /// GPU clocks stay in MHz on both the axis and the readout: "1,578 MHz".
    static func frequencyMHz(_ mhz: Double?) -> String {
        guard let mhz, mhz.isFinite, mhz > 0 else { return dash }
        return "\(count(Int(mhz.rounded()))) MHz"
    }

    /// Fixed-decimal watts for lists where values must line up: "0.19 W", "12.45 W".
    static func watts(_ watts: Double?, decimals: Int = 2) -> String {
        guard let watts, watts.isFinite else { return dash }
        return String(format: "%.\(decimals)f W", watts)
    }

    /// Menu bar: "4.4G" / "912M".
    static func frequencyCompact(_ mhz: Double?) -> String {
        guard let mhz, mhz.isFinite, mhz > 0 else { return dash }
        return mhz >= 1000 ? String(format: "%.1fG", mhz / 1000) : String(format: "%.0fM", mhz)
    }

    // MARK: Power

    /// One unit and precision for every power reading in the window: "0.15 W", "3.42 W", "11.66 W".
    /// (The menu bar keeps its compact form, see `powerCompact`.)
    static func power(_ watts: Double?) -> String {
        guard let watts, watts.isFinite else { return dash }
        return String(format: abs(watts) < 1000 ? "%.2f W" : "%.0f W", watts)
    }

    /// Menu bar: "28mW", "1.2W", "12W".
    static func powerCompact(_ watts: Double?) -> String {
        guard let watts, watts.isFinite else { return dash }
        if abs(watts) < 1 { return String(format: "%.0fmW", watts * 1000) }
        return abs(watts) < 10 ? String(format: "%.1fW", watts) : String(format: "%.0fW", watts)
    }

    // MARK: Electrical

    static func voltage(_ volts: Double?) -> String {
        guard let volts, volts.isFinite else { return dash }
        return String(format: "%.3f V", volts)
    }

    static func current(_ amps: Double?) -> String {
        guard let amps, amps.isFinite else { return dash }
        return String(format: "%.3f A", amps)
    }

    static func rpm(_ rpm: Double?) -> String {
        guard let rpm, rpm.isFinite else { return dash }
        return "\(count(Int(rpm.rounded()))) RPM"
    }

    static func sensorValue(_ value: Double?, kind: SensorKind) -> String {
        switch kind {
        case .temperature: return temperature(value, precise: true)
        case .power: return power(value)
        case .voltage: return voltage(value)
        case .current: return current(value)
        case .fan: return rpm(value)
        }
    }

    // MARK: Sizes and rates

    private static let binaryUnits = ["B", "KB", "MB", "GB", "TB", "PB"]

    private static func trimmed(_ value: Double, decimals: Int) -> String {
        let text = String(format: "%.\(decimals)f", value)
        guard decimals > 0, text.contains(".") else { return text }
        var t = text
        while t.hasSuffix("0") { t.removeLast() }
        if t.hasSuffix(".") { t.removeLast() }
        return t
    }

    /// Binary units as Activity Monitor shows them: "11.8 GB", "16 GB", "512 MB".
    /// `fixed` keeps the decimals ("3.0 GB") so values in a column or legend line up.
    static func bytes(_ value: UInt64?, decimals: Int = 1, fixed: Bool = false) -> String {
        guard let value else { return dash }
        return bytes(Double(value), decimals: decimals, fixed: fixed)
    }

    static func bytes(_ value: Double, decimals: Int = 1, fixed: Bool = false) -> String {
        var v = abs(value)
        var i = 0
        while v >= 1024 && i < binaryUnits.count - 1 {
            v /= 1024
            i += 1
        }
        if i == 0 { return String(format: "%.0f B", v) }
        return "\(fixed ? String(format: "%.\(decimals)f", v) : trimmed(v, decimals: decimals)) \(binaryUnits[i])"
    }

    /// Storage capacities in decimal units like Finder: "49.2 GB", "24 TB".
    static func storage(_ value: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var v = Double(max(0, value))
        var i = 0
        while v >= 1000 && i < units.count - 1 {
            v /= 1000
            i += 1
        }
        return i == 0 ? "\(Int(v)) B" : "\(trimmed(v, decimals: v >= 100 ? 0 : 1)) \(units[i])"
    }

    /// "1.2 MB/s", "350 KB/s", "0 B/s".
    static func rate(_ bytesPerSecond: Double?) -> String {
        guard let bytesPerSecond, bytesPerSecond.isFinite else { return dash }
        var v = max(0, bytesPerSecond)
        var i = 0
        while v >= 1024 && i < 3 {
            v /= 1024
            i += 1
        }
        let unit = ["B/s", "KB/s", "MB/s", "GB/s"][i]
        if i == 0 { return String(format: "%.0f %@", v, unit) }
        return String(format: v >= 100 ? "%.0f %@" : "%.1f %@", v, unit)
    }

    /// Narrow places (sidebar badge): "13 KB/s", "1.2 MB/s".
    static func rateShort(_ bytesPerSecond: Double?) -> String {
        guard let bytesPerSecond, bytesPerSecond.isFinite else { return dash }
        var v = max(0, bytesPerSecond)
        var i = 0
        while v >= 1024 && i < 3 {
            v /= 1024
            i += 1
        }
        let unit = ["B/s", "KB/s", "MB/s", "GB/s"][i]
        return String(format: v >= 10 || i == 0 ? "%.0f %@" : "%.1f %@", v, unit)
    }

    /// Menu bar: "1.2M", "350K".
    static func rateCompact(_ bytesPerSecond: Double?) -> String {
        guard let bytesPerSecond, bytesPerSecond.isFinite else { return dash }
        var v = max(0, bytesPerSecond)
        var i = 0
        while v >= 1024 && i < 3 {
            v /= 1024
            i += 1
        }
        let unit = ["B", "K", "M", "G"][i]
        return v >= 100 || i == 0 ? String(format: "%.0f%@", v, unit) : String(format: "%.1f%@", v, unit)
    }

    // MARK: Counts and time

    static func count(_ value: Int) -> String { value.formatted(.number.grouping(.automatic)) }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        let days = s / 86400, hours = (s % 86400) / 3600, minutes = (s % 3600) / 60
        if days > 0 { return String(localized: "\(days)일 \(hours)시간 \(minutes)분") }
        if hours > 0 { return String(localized: "\(hours)시간 \(minutes)분") }
        if minutes > 0 { return String(localized: "\(minutes)분 \(s % 60)초") }
        return String(localized: "\(s)초")
    }

    static func number(_ value: Double?, decimals: Int = 2) -> String {
        guard let value, value.isFinite else { return dash }
        return String(format: "%.\(decimals)f", value)
    }

    static func relativeTime(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s <= 0 { return String(localized: "지금") }
        if s < 60 { return String(localized: "\(s)초 전") }
        if s < 3600 { return s % 60 == 0 ? String(localized: "\(s / 60)분 전") : String(localized: "\(s / 60)분 \(s % 60)초 전") }
        return String(localized: "\(s / 3600)시간 \((s % 3600) / 60)분 전")
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    static func clockTime(_ timestamp: Double) -> String {
        clockFormatter.string(from: Date(timeIntervalSince1970: timestamp))
    }

    // MARK: Chart axes (ticks only; values elsewhere use the full formatters)

    /// Smallest number of decimals that represents `step` exactly.
    static func decimals(forStep step: Double) -> Int {
        guard step > 0, step.isFinite else { return 0 }
        for d in 0...3 {
            let scaled = step * pow(10, Double(d))
            if abs(scaled - scaled.rounded()) < 1e-6 { return d }
        }
        return 3
    }

    enum Axis {
        case percent, temperature, frequency, frequencyMHz, power, bytes, rate, rpm, plain

        /// Widest typical value, used to reserve space so live values don't shift their neighbours.
        var template: String {
            switch self {
            case .percent: return "100%"
            case .temperature: return "100°C"
            case .frequency: return "0.00 GHz"
            case .frequencyMHz: return "0,000 MHz"
            case .power: return "00.00 W"
            case .bytes: return "000.0 MB"
            case .rate: return "00.0 KB/s"
            case .rpm: return "0,000 RPM"
            case .plain: return "0.000"
            }
        }
    }

    static func axis(_ value: Double, step: Double, kind: Axis, top: Double) -> String {
        switch kind {
        case .percent: return String(format: "%.0f%%", value)
        case .temperature:
            return String(format: "%.0f°", convertTemperature(value))
        case .frequency:
            if top >= 1000 { return String(format: "%.\(min(2, decimals(forStep: step / 1000)))f GHz", value / 1000) }
            return String(format: "%.0f MHz", value)
        case .frequencyMHz:
            return "\(count(Int(value.rounded()))) MHz"
        case .power:
            // Watts throughout, like the readouts: "0.5 W", "0.25 W", "10 W".
            return String(format: "%.\(decimals(forStep: step))f W", value)
        case .bytes, .rate:
            var unit = 1.0, i = 0
            while top / unit >= 1024 && i < binaryUnits.count - 1 {
                unit *= 1024
                i += 1
            }
            let label = String(format: "%.\(decimals(forStep: step / unit))f %@", value / unit, binaryUnits[i])
            return kind == .rate ? label + "/s" : label
        case .rpm: return count(Int(value.rounded()))
        case .plain: return String(format: "%.\(decimals(forStep: step))f", value)
        }
    }
}
