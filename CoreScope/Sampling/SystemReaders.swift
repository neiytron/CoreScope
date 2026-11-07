import Foundation
import IOKit

// MARK: - CPU load

final class CPULoadReader {
    private let host = mach_host_self()
    private var previous: [[UInt32]] = []
    private var processorSet: processor_set_name_t = 0

    init() {
        _ = processor_set_default(host, &processorSet)
    }

    /// Per-logical-CPU load since the previous call.
    func read() -> [CoreLoad] {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [] }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        var current: [[UInt32]] = []
        current.reserveCapacity(Int(cpuCount))
        for cpu in 0..<Int(cpuCount) {
            let base = cpu * Int(CPU_STATE_MAX)
            current.append([
                UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]),
            ])
        }
        defer { previous = current }
        guard previous.count == current.count else { return current.map { _ in CoreLoad.zero } }
        return zip(current, previous).map { cur, prev in
            let user = Double(cur[0] &- prev[0])
            let system = Double(cur[1] &- prev[1])
            let idle = Double(cur[2] &- prev[2])
            let nice = Double(cur[3] &- prev[3])
            let total = user + system + idle + nice
            guard total > 0 else { return CoreLoad.zero }
            return CoreLoad(user: user / total, system: system / total, nice: nice / total, idle: idle / total)
        }
    }

    func loadAverage() -> [Double] {
        var loads = [Double](repeating: 0, count: 3)
        let n = getloadavg(&loads, 3)
        return n == 3 ? loads : [0, 0, 0]
    }

    func taskCounts() -> (tasks: Int, threads: Int) {
        var info = processor_set_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<processor_set_load_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                processor_set_statistics(processorSet, PROCESSOR_SET_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, 0) }
        return (Int(info.task_count), Int(info.thread_count))
    }
}

// MARK: - Memory

final class MemoryReader {
    private let host = mach_host_self()
    private let pageSize: UInt64
    private let total = ProcessInfo.processInfo.physicalMemory
    private var previous: vm_statistics64?
    private var previousTime = Date()

    init() {
        pageSize = UInt64(SystemInfoProvider.sysctlInt("hw.pagesize") ?? 16384)
    }

    func read() -> MemorySample {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        var sample = MemorySample()
        sample.total = total
        guard kr == KERN_SUCCESS else { return sample }

        // Same decomposition as Activity Monitor.
        let app = UInt64(stats.internal_page_count) &- UInt64(stats.purgeable_count)
        sample.app = app * pageSize
        sample.wired = UInt64(stats.wire_count) * pageSize
        sample.compressed = UInt64(stats.compressor_page_count) * pageSize
        sample.cached = (UInt64(stats.external_page_count) + UInt64(stats.purgeable_count)) * pageSize
        sample.used = min(total, sample.app + sample.wired + sample.compressed)
        // Unused memory: what is neither in use nor holding cached files, so the composition adds up to the total.
        sample.free = total > sample.used + sample.cached ? total - sample.used - sample.cached : 0

        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            sample.swapTotal = swap.xsu_total
            sample.swapUsed = swap.xsu_used
        }
        sample.pressureLevel = SystemInfoProvider.sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1
        if let level = SystemInfoProvider.sysctlInt("kern.memorystatus_level") { sample.availablePercent = Double(level) }

        let now = Date()
        if let prev = previous {
            let dt = max(0.001, now.timeIntervalSince(previousTime))
            func rate(_ a: UInt64, _ b: UInt64) -> Double { a >= b ? Double(a - b) / dt : 0 }
            sample.pageInsPerSec = rate(stats.pageins, prev.pageins)
            sample.pageOutsPerSec = rate(stats.pageouts, prev.pageouts)
            sample.swapInsPerSec = rate(stats.swapins, prev.swapins)
            sample.swapOutsPerSec = rate(stats.swapouts, prev.swapouts)
            sample.compressionsPerSec = rate(stats.compressions, prev.compressions)
            sample.decompressionsPerSec = rate(stats.decompressions, prev.decompressions)
        }
        previous = stats
        previousTime = now
        return sample
    }
}

// MARK: - GPU utilization (IOAccelerator PerformanceStatistics)

final class GPUStatsReader {
    func read() -> (device: Double?, renderer: Double?, tiler: Double?, inUse: UInt64?, allocated: UInt64?) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return (nil, nil, nil, nil, nil)
        }
        defer { IOObjectRelease(iterator) }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let stats = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            func number(_ key: String) -> Double? { (stats[key] as? NSNumber)?.doubleValue }
            guard let device = number("Device Utilization %") ?? number("GPU Activity(%)") else { continue }
            return (device / 100,
                    number("Renderer Utilization %").map { $0 / 100 },
                    number("Tiler Utilization %").map { $0 / 100 },
                    (stats["In use system memory"] as? NSNumber)?.uint64Value,
                    (stats["Alloc system memory"] as? NSNumber)?.uint64Value)
        }
        return (nil, nil, nil, nil, nil)
    }
}

// MARK: - Clocks & unprivileged energy (IOReport)

/// CPU/GPU frequencies from DVFS state residencies (the same method `powermetrics` uses), and the GPU energy counter,
/// the one Energy Model counter macOS keeps running for unprivileged readers. The other Energy Model counters (CPU,
/// clusters, ANE, DRAM) advance only while a privileged client samples them, so reading them here on our own clock
/// would mix sampling periods; the helper path reads them in step with powermetrics instead (see HelperClient).
final class ClockReader {
    struct Result {
        var clusters: [String: FrequencyReading] = [:]
        var cores: [Int: FrequencyReading] = [:]
        var gpu: FrequencyReading?
        var gpuPower: Double?
    }

    private let sampler: IOReportSampler?
    private let info: StaticSystemInfo

    init(info: StaticSystemInfo) {
        self.info = info
        sampler = IOReportSampler(filteredGroups: [
            ("CPU Stats", "CPU Core Performance States", nil),
            ("CPU Stats", "CPU Complex Performance States", nil),
            ("GPU Stats", "GPU Performance States", ["GPUPH"]),
            ("Energy Model", nil, ["GPU Energy"]),
        ])
        _ = sampler?.sampleDelta()
    }

    var isAvailable: Bool { sampler != nil }

    static func frequency(states: [(name: String, residency: Int64)], table: [Double]) -> FrequencyReading {
        let idleNames: Set<String> = ["IDLE", "DOWN", "OFF"]
        var firstActive = 0
        while firstActive < states.count && idleNames.contains(states[firstActive].name.uppercased()) { firstActive += 1 }
        let total = states.reduce(0.0) { $0 + Double($1.residency) }
        let active = Array(states[firstActive...])
        let activeTotal = active.reduce(0.0) { $0 + Double($1.residency) }
        var weighted = 0.0
        var fractions: [Double] = []
        fractions.reserveCapacity(active.count)
        for (i, state) in active.enumerated() {
            let freq = i < table.count ? table[i] : (table.last ?? 0)
            weighted += Double(state.residency) * freq
            fractions.append(activeTotal > 0 ? Double(state.residency) / activeTotal : 0)
        }
        return FrequencyReading(mhz: activeTotal > 0 && !table.isEmpty ? weighted / activeTotal : nil,
                                activeResidency: total > 0 ? activeTotal / total : 0,
                                stateFractions: fractions)
    }

    func read() -> Result? {
        guard let sampler, let delta = sampler.sampleDelta(), delta.elapsed > 0 else { return nil }
        var result = Result()
        var coreChannels: [CoreKind: [(String, FrequencyReading)]] = [:]
        var clusterChannels: [CoreKind: [FrequencyReading]] = [:]
        var gpuEnergy: Double?

        func table(for kind: CoreKind) -> [Double] {
            info.clusters.first { $0.kind == kind }?.frequenciesMHz ?? []
        }
        func kind(of channel: String) -> CoreKind? {
            if channel.hasPrefix("ECPU") { return .efficiency }
            if channel.hasPrefix("PCPU") { return .performance }
            return nil
        }

        for ch in delta.channels {
            switch (ch.group, ch.subgroup) {
            case ("CPU Stats", "CPU Core Performance States"):
                guard let k = kind(of: ch.name) else { continue }
                coreChannels[k, default: []].append((ch.name, ClockReader.frequency(states: ch.states, table: table(for: k))))
            case ("CPU Stats", "CPU Complex Performance States"):
                // "ECPM"/"PCPM" are the clusters' memory/uncore domains, not cores.
                guard let k = kind(of: ch.name), !ch.name.hasSuffix("CPM") else { continue }
                clusterChannels[k, default: []].append(ClockReader.frequency(states: ch.states, table: table(for: k)))
            case ("GPU Stats", "GPU Performance States") where ch.name == "GPUPH":
                var gpuTable = info.gpuFrequenciesMHz
                if gpuTable.first == 0 { gpuTable.removeFirst() } // first operating point is "off"
                result.gpu = ClockReader.frequency(states: ch.states, table: gpuTable)
            case ("Energy Model", _):
                guard ch.name == "GPU Energy", ch.format == IOReportChannel.formatSimple, let joules = ch.joules else { continue }
                gpuEnergy = (gpuEnergy ?? 0) + joules / delta.elapsed
            default:
                continue
            }
        }

        // Per-core channels are listed in core order; map them onto logical CPUs of the same kind.
        for (k, channels) in coreChannels {
            let ids = info.cores.filter { $0.kind == k }.map(\.id).sorted()
            for (index, channel) in channels.enumerated() where index < ids.count {
                result.cores[ids[index]] = channel.1
            }
        }
        for (k, readings) in clusterChannels {
            let clusters = info.clusters.filter { $0.kind == k }
            for (index, reading) in readings.enumerated() where index < clusters.count {
                result.clusters[clusters[index].id] = reading
            }
        }
        result.gpuPower = gpuEnergy
        return result
    }
}
