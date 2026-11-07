import Foundation

/// One channel of an IOReport sample (or sample delta).
public struct IOReportChannel {
    public let group: String
    public let subgroup: String
    public let name: String
    public let unit: String
    public let format: Int32
    public let raw: CFDictionary

    public static let formatSimple: Int32 = 1
    public static let formatState: Int32 = 2

    public var integerValue: Int64 { IOReportSimpleGetIntegerValue(raw, 0) }

    public var states: [(name: String, residency: Int64)] {
        let count = IOReportStateGetCount(raw)
        guard count > 0 else { return [] }
        var result: [(String, Int64)] = []
        result.reserveCapacity(Int(count))
        for i in 0..<count {
            let name = (IOReportStateGetNameForIndex(raw, i) as String?) ?? ""
            result.append((name, IOReportStateGetResidency(raw, i)))
        }
        return result
    }

    /// Energy value converted to joules using the channel's unit label, or nil if the unit is not an energy unit.
    public var joules: Double? {
        guard let scale = IOReportChannel.energyScale(unit) else { return nil }
        return Double(integerValue) * scale
    }

    public static func energyScale(_ unit: String) -> Double? {
        switch unit.trimmingCharacters(in: .whitespaces) {
        case "J": return 1
        case "mJ": return 1e-3
        case "uJ", "µJ": return 1e-6
        case "nJ": return 1e-9
        default: return nil
        }
    }
}

/// Wraps an IOReport subscription and produces per-interval deltas.
public final class IOReportSampler {
    private let handle: OpaquePointer
    public private(set) var channelCount = 0

    public convenience init?(groups: [(String, String?)]) {
        self.init(filteredGroups: groups.map { ($0.0, $0.1, nil) })
    }

    /// `channels`: optional list of channel names to keep for that group.
    public init?(filteredGroups groups: [(String, String?, [String]?)]) {
        guard let r = cs_ioreport_create() else { return nil }
        var total = 0
        for (group, subgroup, channels) in groups {
            let filter = channels?.joined(separator: ",")
            total += Int(cs_ioreport_add_group_filtered(r, group, subgroup, filter))
        }
        guard total > 0, cs_ioreport_subscribe(r) else {
            cs_ioreport_destroy(r)
            return nil
        }
        handle = r
        channelCount = total
    }

    deinit { cs_ioreport_destroy(handle) }

    /// Returns channels of the delta since the previous call. The first call primes the sampler and returns nil.
    public func sampleDelta() -> (channels: [IOReportChannel], elapsed: Double)? {
        var elapsed: Double = 0
        guard let delta = cs_ioreport_copy_delta(handle, &elapsed) else { return nil }
        return (IOReportSampler.channels(of: delta), elapsed)
    }

    /// Absolute (non-delta) sample.
    public func sampleAbsolute() -> [IOReportChannel] {
        guard let sample = cs_ioreport_copy_sample(handle) else { return [] }
        return IOReportSampler.channels(of: sample)
    }

    public static func channels(of sample: CFDictionary) -> [IOReportChannel] {
        let dict = sample as NSDictionary
        guard let items = dict["IOReportChannels"] as? [NSDictionary] else { return [] }
        var result: [IOReportChannel] = []
        result.reserveCapacity(items.count)
        for item in items {
            let cf = item as CFDictionary
            result.append(IOReportChannel(
                group: (IOReportChannelGetGroup(cf) as String?) ?? "",
                subgroup: (IOReportChannelGetSubGroup(cf) as String?) ?? "",
                name: (IOReportChannelGetChannelName(cf) as String?) ?? "",
                unit: ((IOReportChannelGetUnitLabel(cf) as String?) ?? "").trimmingCharacters(in: .whitespaces),
                format: IOReportChannelGetFormat(cf),
                raw: cf
            ))
        }
        return result
    }
}

/// Energy Model channel classification shared by the app (unprivileged GPU energy) and the helper (all channels).
public enum EnergyChannels {
    /// Per-core detail channels ("ECPUDTL00", ...) are skipped: they are fine-grained and not reported by powermetrics.
    public static func isDetailChannel(_ name: String) -> Bool { name.contains("DTL") }

    public static func isCPUTotal(_ name: String) -> Bool { name == "CPU Energy" || name.hasSuffix("_CPU Energy") }

    public static func isANE(_ name: String) -> Bool {
        guard name.hasPrefix("ANE") else { return false }
        let rest = name.dropFirst(3)
        return rest.allSatisfy { $0.isNumber || $0 == "_" }
    }

    public static func isDRAM(_ name: String) -> Bool { name == "DRAM" || name.hasPrefix("DRAM") && !name.contains("SRAM") }
}
