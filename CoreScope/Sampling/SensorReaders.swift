import Foundation

enum FourCC {
    static func string(_ value: UInt32) -> String {
        let bytes = [UInt8(value >> 24 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)]
        return String(decoding: bytes, as: UTF8.self)
    }

    static func code(_ string: String) -> UInt32 {
        var result: UInt32 = 0
        for byte in string.utf8.prefix(4) { result = result << 8 | UInt32(byte) }
        return result
    }
}

enum SMCDecoder {
    /// Types that represent physical measurements (excludes flags and raw integers).
    static func isMeasurementType(_ type: String, size: UInt32) -> Bool {
        if type == "flt " { return size == 4 }
        if type == "ioft" { return size == 8 }
        if type.hasPrefix("sp") || type.hasPrefix("fp") { return size == 2 }
        return false
    }

    static func decode(type: String, size: UInt32, bytes: [UInt8]) -> Double? {
        guard bytes.count >= Int(size) else { return nil }
        func be16() -> UInt16 { UInt16(bytes[0]) << 8 | UInt16(bytes[1]) }
        switch type {
        case "flt ":
            guard size == 4 else { return nil }
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            let value = Double(Float(bitPattern: bits))
            return value.isFinite ? value : nil
        case "ioft":
            guard size == 8 else { return nil }
            var raw: UInt64 = 0
            for i in 0..<8 { raw |= UInt64(bytes[i]) << (8 * UInt64(i)) }
            return Double(raw) / 65536.0
        case "ui8 ", "flag": return Double(bytes[0])
        case "ui16": return Double(be16())
        case "ui32": return Double(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
        case "si8 ": return Double(Int8(bitPattern: bytes[0]))
        case "si16": return Double(Int16(bitPattern: be16()))
        default:
            let chars = Array(type)
            guard chars.count == 4, size == 2, let fraction = Int(String(chars[3]), radix: 16) else { return nil }
            if type.hasPrefix("sp") { return Double(Int16(bitPattern: be16())) / Double(1 << fraction) }
            if type.hasPrefix("fp") { return Double(be16()) / Double(1 << fraction) }
            return nil
        }
    }
}

/// Names and groups for SMC keys. Unknown keys keep their raw 4-character code so nothing is mislabeled.
enum SensorCatalog {
    static func temperature(_ key: String, chip: String) -> (SensorGroup, String) {
        // M5 Pro/Max, measured on an M5 Max by loading one kind of core at a time: "Tp0" follows the Super cores (three
        // keys per core) and "Tm", the memory on other chips, the Performance cores. "Tp1" follows both about equally;
        // "Tm0y" and "Tm2T" sit by the Super cores without belonging to one.
        if chip.contains("M5"), SystemInfoProvider.hasMClusters {
            if key.hasPrefix("Tp0") { return (.cpuSuper, String(localized: "슈퍼 코어 영역")) }
            if key == "Tm0y" || key == "Tm2T" { return (.cpu, "CPU") }
            if key.hasPrefix("Tm") { return (.cpuPerformance, String(localized: "성능 코어 영역")) }
            if key.hasPrefix("Tp") { return (.cpu, "CPU") }
        }
        switch key {
        case "TPDX": return (.pmu, String(localized: "PMU 다이 (최고)"))
        case "TRDX": return (.pmu, String(localized: "PMU2 다이 (최고)"))
        case "Tm0p": return (.memory, String(localized: "메모리 근접 1"))
        case "Tm1p": return (.memory, String(localized: "메모리 근접 2"))
        case "Tm2p": return (.memory, String(localized: "메모리 근접 3"))
        case "TW0P": return (.wireless, String(localized: "Wi-Fi / Bluetooth 모듈"))
        case "TB0T", "TB1T", "TB2T", "TB3T": return (.battery, String(localized: "배터리 \(String(key.dropFirst(2).prefix(1)))"))
        case "TC0P": return (.cpu, String(localized: "CPU 근접"))
        case "TC0D", "TC0E", "TC0F": return (.cpu, String(localized: "CPU 다이오드"))
        case "TCAD": return (.cpu, String(localized: "CPU 패키지"))
        case "TG0P": return (.gpu, String(localized: "GPU 근접"))
        case "TG0D": return (.gpu, String(localized: "GPU 다이오드"))
        default: break
        }
        // Apple M3 family uses "Tf" keys for P-cores and GPU.
        if chip.contains("M3"), key.hasPrefix("Tf") {
            if key.hasPrefix("Tf0") || key.hasPrefix("Tf4") { return (.cpuPerformance, String(localized: "성능 코어 영역")) }
            if key.hasPrefix("Tf1") || key.hasPrefix("Tf2") { return (.gpu, String(localized: "GPU 영역")) }
        }
        if key.hasPrefix("TPD") { return (.pmu, String(localized: "PMU 다이")) }
        if key.hasPrefix("TRD") { return (.pmu, String(localized: "PMU2 다이")) }
        if key.hasPrefix("Tp") {
            return SystemInfoProvider.hasSuperCores ? (.cpuSuper, String(localized: "슈퍼 코어 영역"))
                : (.cpuPerformance, String(localized: "성능 코어 영역"))
        }
        if key.hasPrefix("Te") { return (.cpuEfficiency, String(localized: "효율 코어 영역")) }
        if key.hasPrefix("Tg") { return (.gpu, String(localized: "GPU 영역")) }
        if key.hasPrefix("Ts") { return (.soc, String(localized: "SoC 영역")) }
        if key.hasPrefix("TH") { return (.storage, "SSD (NAND)") }
        if key.hasPrefix("Tm") { return (.memory, String(localized: "메모리")) }
        if key.hasPrefix("TC") { return (.cpu, "CPU") }
        if key.hasPrefix("TG") { return (.gpu, "GPU") }
        if key.hasPrefix("TB") { return (.battery, String(localized: "배터리")) }
        return (.other, String(localized: "온도 센서"))
    }

    static func power(_ key: String) -> (SensorGroup, String) {
        switch key {
        case "PSTR": return (.mainboard, String(localized: "시스템 전체 전력"))
        case "PDTR": return (.mainboard, String(localized: "DC 입력 전력"))
        case "PD0R": return (.mainboard, String(localized: "DC 입력 전력 (PD0R)"))
        case "PPBR": return (.battery, String(localized: "배터리 전력"))
        case "PC0C": return (.cpu, String(localized: "CPU 코어 전력"))
        case "PCPC": return (.cpu, String(localized: "CPU 패키지 전력"))
        case "PCPT": return (.cpu, String(localized: "CPU 패키지 총전력"))
        case "PG0R": return (.gpu, String(localized: "GPU 전력"))
        default: return (.mainboard, String(localized: "전원 레일"))
        }
    }

    static func voltage(_ key: String) -> (SensorGroup, String) {
        switch key {
        case "VD0R": return (.mainboard, String(localized: "DC 입력 전압"))
        case "VBAT", "B0AV": return (.battery, String(localized: "배터리 전압"))
        case "VRTC": return (.mainboard, String(localized: "RTC 전압"))
        default: return (.mainboard, String(localized: "전압 레일"))
        }
    }

    static func current(_ key: String) -> (SensorGroup, String) {
        switch key {
        case "ID0R": return (.mainboard, String(localized: "DC 입력 전류"))
        case "IBAC", "B0AC": return (.battery, String(localized: "배터리 전류"))
        default: return (.mainboard, String(localized: "전류 레일"))
        }
    }

    static func hid(_ name: String) -> (SensorGroup, String) {
        let lower = name.lowercased()
        if lower.hasPrefix("pacc") { return (SystemInfoProvider.hasSuperCores ? .cpuSuper : .cpuPerformance, name) }
        if lower.hasPrefix("eacc") { return (.cpuEfficiency, name) }
        if lower.hasPrefix("gpu") { return (.gpu, name) }
        if lower.hasPrefix("soc") || lower.hasPrefix("ane") || lower.hasPrefix("isp") { return (.soc, name) }
        if lower.contains("nand") { return (.storage, name) }
        if lower.contains("battery") || lower.contains("gas gauge") { return (.battery, name) }
        if lower.hasPrefix("pmu") || lower.hasPrefix("pmgr") { return (.pmu, name) }
        return (.other, name)
    }
}

/// Reads every measurement key the SMC exposes (temperatures, power, voltage, current, fans).
final class SMCSensorReader {
    struct Entry {
        let code: UInt32
        let key: String
        let size: UInt32
        let type: String
        let kind: SensorKind
        let group: SensorGroup
        let name: String
    }

    struct FanKeys {
        let index: Int
        var actual: Entry?
        var minimum: Entry?
        var maximum: Entry?
        var target: Entry?
        var mode: Entry?
    }

    private(set) var isAvailable = false
    private(set) var entries: [Entry] = []
    private var fans: [FanKeys] = []
    private var buffer = [UInt8](repeating: 0, count: 32)
    /// Last value of every entry (sample-and-hold for keys that are not read every tick).
    private var lastValues: [String: Double] = [:]

    /// Keys needed every tick: CPU/GPU temperatures (averages, maxima) and system power.
    private func isCore(_ entry: Entry) -> Bool {
        if entry.kind == .temperature {
            return entry.group == .gpu || SensorGroup.cpuGroups.contains(entry.group)
        }
        return ["PSTR", "PDTR", "PPBR"].contains(entry.key)
    }

    init(chipName: String) {
        guard cs_smc_open() == 0 else { return }
        isAvailable = true
        let count = cs_smc_key_count()
        var fanCount = 0
        var byKey: [String: (UInt32, UInt32, String)] = [:]
        for index in 0..<count {
            var code: UInt32 = 0
            guard cs_smc_key_at_index(index, &code) else { continue }
            let key = FourCC.string(code)
            guard let first = key.first, "TPVIF".contains(first) else { continue }
            var size: UInt32 = 0, type: UInt32 = 0, attributes: UInt8 = 0
            guard cs_smc_key_info(code, &size, &type, &attributes) else { continue }
            let typeString = FourCC.string(type)
            byKey[key] = (code, size, typeString)
            if key == "FNum", let value = rawValue(code: code, size: size, type: typeString) { fanCount = Int(value) }

            guard first != "F", SMCDecoder.isMeasurementType(typeString, size: size) else { continue }
            let kind: SensorKind
            let classification: (SensorGroup, String)
            switch first {
            case "T":
                // Skip disconnected sensors (they read 0 or nonsense).
                guard let value = rawValue(code: code, size: size, type: typeString), value > 0.5, value < 150 else { continue }
                kind = .temperature
                classification = SensorCatalog.temperature(key, chip: chipName)
            case "P":
                kind = .power
                classification = SensorCatalog.power(key)
            case "V":
                kind = .voltage
                classification = SensorCatalog.voltage(key)
            case "I":
                kind = .current
                classification = SensorCatalog.current(key)
            default:
                continue
            }
            entries.append(Entry(code: code, key: key, size: size, type: typeString, kind: kind,
                                 group: classification.0, name: classification.1))
        }
        func entry(_ key: String, name: String) -> Entry? {
            guard let (code, size, type) = byKey[key], SMCDecoder.isMeasurementType(type, size: size) else { return nil }
            return Entry(code: code, key: key, size: size, type: type, kind: .fan, group: .mainboard, name: name)
        }
        func flagEntry(_ key: String) -> Entry? {
            guard let (code, size, type) = byKey[key] else { return nil }
            return Entry(code: code, key: key, size: size, type: type, kind: .fan, group: .mainboard, name: key)
        }
        for i in 0..<fanCount {
            fans.append(FanKeys(index: i,
                                actual: entry("F\(i)Ac", name: String(localized: "팬 \(i + 1)")),
                                minimum: entry("F\(i)Mn", name: String(localized: "팬 \(i + 1) 최소")),
                                maximum: entry("F\(i)Mx", name: String(localized: "팬 \(i + 1) 최대")),
                                target: entry("F\(i)Tg", name: String(localized: "팬 \(i + 1) 목표")),
                                mode: flagEntry("F\(i)Md")))
        }
    }

    private func rawValue(code: UInt32, size: UInt32, type: String) -> Double? {
        guard cs_smc_read(code, size, &buffer) else { return nil }
        return SMCDecoder.decode(type: type, size: size, bytes: buffer)
    }

    private func value(_ entry: Entry?) -> Double? {
        guard let entry else { return nil }
        return rawValue(code: entry.code, size: entry.size, type: entry.type)
    }

    /// `full`: read every key; otherwise only core and `pinned` keys are refreshed.
    func read(full: Bool = true, pinned: Set<String> = []) -> (sensors: [SensorReading], fans: [FanSample]) {
        guard isAvailable else { return ([], []) }
        var sensors: [SensorReading] = []
        sensors.reserveCapacity(entries.count + fans.count)
        for entry in entries {
            let refresh = full || isCore(entry) || pinned.contains(entry.key) || lastValues[entry.key] == nil
            let fresh = refresh ? value(entry) : nil
            if let fresh { lastValues[entry.key] = fresh }
            guard let v = refresh ? fresh : lastValues[entry.key] else { continue }
            if entry.kind == .temperature && (v <= 0.5 || v >= 150) { continue }
            sensors.append(SensorReading(id: "smc.\(entry.key)", source: .smc, key: entry.key, name: entry.name,
                                         group: entry.group, kind: entry.kind, value: v))
        }
        var fanSamples: [FanSample] = []
        for fan in fans {
            let sample = FanSample(id: fan.index, rpm: value(fan.actual), minRPM: value(fan.minimum),
                                   maxRPM: value(fan.maximum), targetRPM: value(fan.target),
                                   mode: value(fan.mode).map { Int($0) })
            fanSamples.append(sample)
            if let rpm = sample.rpm, let key = fan.actual?.key {
                sensors.append(SensorReading(id: "smc.\(key)", source: .smc, key: key, name: String(localized: "팬 \(fan.index + 1) 속도"),
                                             group: .mainboard, kind: .fan, value: rpm))
            }
        }
        return (sensors, fanSamples)
    }
}

/// Apple Silicon temperature sensors exposed through the IOHIDEventSystem (PMU dies, NAND, battery gauge).
final class HIDSensorReader {
    private var buffer = [cs_hid_reading](repeating: cs_hid_reading(), count: 160)

    func read() -> [SensorReading] {
        let count = Int(cs_hid_read_sensors(0, &buffer, Int32(buffer.count)))
        var result: [SensorReading] = []
        var seen = Set<String>()
        for i in 0..<count {
            var reading = buffer[i]
            let name = withUnsafePointer(to: &reading.name) {
                $0.withMemoryRebound(to: CChar.self, capacity: 128) { String(cString: $0) }
            }
            let value = reading.value
            guard !name.isEmpty, value > 0.5, value < 150, !seen.contains(name) else { continue }
            seen.insert(name)
            let (group, display) = SensorCatalog.hid(name)
            result.append(SensorReading(id: "hid.\(name)", source: .hid, key: name, name: display,
                                        group: group, kind: .temperature, value: value))
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
