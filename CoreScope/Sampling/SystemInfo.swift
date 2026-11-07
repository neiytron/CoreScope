import Foundation
import IOKit
import Metal

/// Static (or rarely changing) description of the machine, CPU-Z style.
struct StaticSystemInfo: Sendable {
    var modelIdentifier = ""
    var modelName: String?
    var modelNumber: String?
    var chipName = ""
    var osVersion = ""
    var kernelVersion = ""
    var architecture = ""
    var bootTime = Date()
    var physicalMemory: UInt64 = 0
    var memoryType: String?
    var memoryManufacturer: String?
    var pageSize = 0
    var cacheLineSize = 0
    var logicalCPUs = 0
    var physicalCPUs = 0
    var cores: [CoreTopology] = []
    var clusters: [ClusterTopology] = []
    var gpuName: String?
    var gpuCoreCount: Int?
    var gpuFrequenciesMHz: [Double] = []
    var gpuVendor: String?
    var metal: MetalInfo?
    var isaFeatures: [String] = []
    var displays: [DisplayInfo] = []
    var isAppleSilicon = false

    func cluster(for coreID: Int) -> ClusterTopology? { clusters.first { $0.coreIDs.contains(coreID) } }
}

struct MetalInfo: Sendable {
    var name: String
    var families: [String]
    var hasUnifiedMemory: Bool
    var recommendedWorkingSet: UInt64
    var maxThreadsPerThreadgroup: Int
    var maxBufferLength: UInt64
    var supportsRaytracing: Bool
    var isLowPower: Bool
}

struct DisplayInfo: Sendable, Identifiable {
    var id: String { name + resolution }
    var name: String
    var resolution: String
    var refreshRate: String?
    var isMain: Bool
}

enum SystemInfoProvider {
    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    static func sysctlInt(_ name: String) -> Int? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        if size == 4 { return Int(Int32(truncatingIfNeeded: value)) }
        return Int(value)
    }

    static func gather() -> StaticSystemInfo {
        var info = StaticSystemInfo()
        info.modelIdentifier = sysctlString("hw.model") ?? "Mac"
        info.chipName = sysctlString("machdep.cpu.brand_string") ?? "Unknown CPU"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let build = sysctlString("kern.osversion") ?? ""
        info.osVersion = "macOS \(os.majorVersion).\(os.minorVersion)" + (os.patchVersion > 0 ? ".\(os.patchVersion)" : "") + (build.isEmpty ? "" : " (\(build))")
        info.kernelVersion = "Darwin " + (sysctlString("kern.osrelease") ?? "")
        var uts = utsname()
        uname(&uts)
        info.architecture = withUnsafePointer(to: &uts.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) }
        }
        info.isAppleSilicon = info.architecture.hasPrefix("arm64")
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 {
            info.bootTime = Date(timeIntervalSince1970: Double(boot.tv_sec) + Double(boot.tv_usec) / 1e6)
        }
        info.physicalMemory = ProcessInfo.processInfo.physicalMemory
        info.pageSize = sysctlInt("hw.pagesize") ?? 4096
        info.cacheLineSize = sysctlInt("hw.cachelinesize") ?? 64
        info.logicalCPUs = sysctlInt("hw.logicalcpu") ?? ProcessInfo.processInfo.processorCount
        info.physicalCPUs = sysctlInt("hw.physicalcpu") ?? info.logicalCPUs

        let tables = dvfsTables()
        (info.cores, info.clusters) = topology(logicalCount: info.logicalCPUs, tables: tables)
        info.gpuFrequenciesMHz = tables.gpu

        let gpu = acceleratorInfo()
        info.gpuName = gpu.name
        info.gpuCoreCount = gpu.cores
        info.metal = metalInfo()
        if info.gpuName == nil { info.gpuName = info.metal?.name }
        info.isaFeatures = isaFeatures()
        return info
    }

    // MARK: Topology

    private struct DTCPU {
        let logicalID: Int
        let kind: CoreKind
        let clusterID: Int
    }

    private static func deviceTreeCPUs() -> [DTCPU] {
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0 else { return [] }
        defer { IOObjectRelease(cpus) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, kIODeviceTreePlane, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [DTCPU] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            var props: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = props?.takeRetainedValue() as? [String: Any] else { continue }
            guard let logical = (dict["logical-cpu-id"] as? NSNumber)?.intValue else { continue }
            var kind = CoreKind.other
            if let data = dict["cluster-type"] as? Data, let first = data.first {
                switch UnicodeScalar(first) {
                case "P": kind = .performance
                case "E": kind = .efficiency
                default: kind = .other
                }
            }
            var clusterID = 0
            if let data = dict["cluster-id"] as? Data, data.count >= 4 {
                clusterID = Int(data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
            } else if let n = dict["cluster-id"] as? NSNumber {
                clusterID = n.intValue
            }
            result.append(DTCPU(logicalID: logical, kind: kind, clusterID: clusterID))
        }
        return result.sorted { $0.logicalID < $1.logicalID }
    }

    private static func topology(logicalCount: Int, tables: (e: [Double], p: [Double], gpu: [Double])) -> ([CoreTopology], [ClusterTopology]) {
        var dt = deviceTreeCPUs()
        if dt.isEmpty {
            // Fallback: hw.perflevel* (Apple Silicon numbers efficiency cores first).
            let levels = sysctlInt("hw.nperflevels") ?? 1
            if levels >= 2 {
                let p = sysctlInt("hw.perflevel0.logicalcpu") ?? 0
                let e = sysctlInt("hw.perflevel1.logicalcpu") ?? 0
                dt = (0..<e).map { DTCPU(logicalID: $0, kind: .efficiency, clusterID: 0) }
                    + (0..<p).map { DTCPU(logicalID: e + $0, kind: .performance, clusterID: 1) }
            } else {
                dt = (0..<logicalCount).map { DTCPU(logicalID: $0, kind: .other, clusterID: 0) }
            }
        }
        let cores = dt.map { CoreTopology(id: $0.logicalID, kind: $0.kind, clusterID: $0.clusterID) }

        // Cache sizes per perf level, matched by level name.
        var caches: [CoreKind: (Int?, Int?, Int?)] = [:]
        let levels = sysctlInt("hw.nperflevels") ?? 0
        for level in 0..<max(levels, 0) {
            let name = sysctlString("hw.perflevel\(level).name") ?? ""
            let kind: CoreKind = name.hasPrefix("Perf") ? .performance : name.hasPrefix("Eff") ? .efficiency : .other
            caches[kind] = (sysctlInt("hw.perflevel\(level).l1icachesize"),
                            sysctlInt("hw.perflevel\(level).l1dcachesize"),
                            sysctlInt("hw.perflevel\(level).l2cachesize"))
        }
        if caches.isEmpty {
            caches[.other] = (sysctlInt("hw.l1icachesize"), sysctlInt("hw.l1dcachesize"), sysctlInt("hw.l2cachesize"))
        }

        var clusters: [ClusterTopology] = []
        for kind in [CoreKind.efficiency, .performance, .other] {
            let ids = Set(cores.filter { $0.kind == kind }.map(\.clusterID)).sorted()
            for (index, clusterID) in ids.enumerated() {
                let members = cores.filter { $0.kind == kind && $0.clusterID == clusterID }.map(\.id)
                let table: [Double] = kind == .efficiency ? tables.e : kind == .performance ? tables.p : []
                let cache = caches[kind] ?? caches[.other] ?? (nil, nil, nil)
                clusters.append(ClusterTopology(id: "\(kind.letter)\(index)", kind: kind, clusterID: clusterID,
                                                coreIDs: members, frequenciesMHz: table,
                                                l1iBytes: cache.0, l1dBytes: cache.1, l2Bytes: cache.2))
            }
        }
        return (cores, clusters)
    }

    // MARK: DVFS tables (pmgr voltage-states)

    private static func dvfsTables() -> (e: [Double], p: [Double], gpu: [Double]) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleARMIODevice"), &iterator) == KERN_SUCCESS else {
            return ([], [], [])
        }
        defer { IOObjectRelease(iterator) }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            var nameBuffer = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(entry, &nameBuffer)
            guard String(cString: nameBuffer) == "pmgr" else { continue }
            func table(_ keys: [String]) -> [Double] {
                for key in keys {
                    guard let data = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? Data, data.count >= 8 else { continue }
                    var raw: [UInt32] = []
                    for offset in stride(from: 0, to: data.count - 7, by: 8) {
                        raw.append(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) })
                    }
                    // M1–M3 store Hz; M4+ CPU tables store kHz (4.5 GHz does not fit in UInt32 Hz).
                    let maxValue = raw.max() ?? 0
                    let divisor: Double = maxValue >= 100_000_000 ? 1_000_000 : 1_000
                    return raw.map { Double($0) / divisor }
                }
                return []
            }
            return (table(["voltage-states1-sram", "voltage-states1"]),
                    table(["voltage-states5-sram", "voltage-states5"]),
                    table(["voltage-states9", "voltage-states9-sram"]))
        }
        return ([], [], [])
    }

    // MARK: GPU

    private static func acceleratorInfo() -> (name: String?, cores: Int?) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return (nil, nil)
        }
        defer { IOObjectRelease(iterator) }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            let model = IORegistryEntryCreateCFProperty(entry, "model" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            let cores = IORegistryEntryCreateCFProperty(entry, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            var name: String?
            if let s = model as? String { name = s } else if let d = model as? Data { name = String(decoding: d.prefix { $0 != 0 }, as: UTF8.self) }
            return (name, (cores as? NSNumber)?.intValue)
        }
        return (nil, nil)
    }

    private static func metalInfo() -> MetalInfo? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let candidates: [(Int, String)] = [
            (1011, "Apple 11"), (1010, "Apple 10"), (1009, "Apple 9"), (1008, "Apple 8"), (1007, "Apple 7"),
            (5002, "Metal 4"), (5001, "Metal 3"), (3003, "Common 3"),
        ]
        var families: [String] = []
        for (raw, name) in candidates {
            if let family = MTLGPUFamily(rawValue: raw), device.supportsFamily(family) { families.append(name) }
        }
        return MetalInfo(
            name: device.name,
            families: families,
            hasUnifiedMemory: device.hasUnifiedMemory,
            recommendedWorkingSet: device.recommendedMaxWorkingSetSize,
            maxThreadsPerThreadgroup: device.maxThreadsPerThreadgroup.width,
            maxBufferLength: UInt64(device.maxBufferLength),
            supportsRaytracing: device.supportsRaytracing,
            isLowPower: device.isLowPower
        )
    }

    // MARK: ISA

    private static func isaFeatures() -> [String] {
        guard let output = run("/usr/sbin/sysctl", ["hw.optional.arm"]) else { return [] }
        return output.split(separator: "\n").compactMap { line -> String? in
            let parts = line.split(separator: ":")
            guard parts.count == 2, parts[1].trimmingCharacters(in: .whitespaces) == "1" else { return nil }
            let name = parts[0].replacingOccurrences(of: "hw.optional.arm.", with: "")
            return name.hasPrefix("FEAT_") ? String(name.dropFirst(5)) : name
        }.sorted()
    }

    static func run(_ path: String, _ args: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }

    /// Marketing name, memory type and displays from system_profiler (slow, called off the main thread).
    /// Serial numbers and UUIDs in the output are ignored.
    static func profilerDetails(into info: inout StaticSystemInfo) {
        guard let output = run("/usr/sbin/system_profiler", ["SPHardwareDataType", "SPMemoryDataType", "SPDisplaysDataType", "-json"]),
              let data = output.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        if let hw = (root["SPHardwareDataType"] as? [[String: Any]])?.first {
            info.modelName = hw["machine_name"] as? String
            info.modelNumber = hw["model_number"] as? String
        }
        if let mem = (root["SPMemoryDataType"] as? [[String: Any]])?.first {
            info.memoryType = mem["dimm_type"] as? String
            info.memoryManufacturer = mem["dimm_manufacturer"] as? String
        }
        if let gpus = root["SPDisplaysDataType"] as? [[String: Any]] {
            var displays: [DisplayInfo] = []
            for gpu in gpus {
                if info.gpuVendor == nil, let vendor = gpu["spdisplays_vendor"] as? String {
                    info.gpuVendor = vendor.replacingOccurrences(of: "sppci_vendor_", with: "")
                }
                for display in gpu["spdisplays_ndrvs"] as? [[String: Any]] ?? [] {
                    let name = display["_name"] as? String ?? "Display"
                    let res = display["_spdisplays_resolution"] as? String
                        ?? display["spdisplays_resolution"] as? String ?? ""
                    let pixels = display["_spdisplays_pixels"] as? String ?? display["spdisplays_pixelresolution"] as? String
                    let main = (display["spdisplays_main"] as? String) == "spdisplays_yes"
                    var resolution = res
                    if let pixels, !pixels.isEmpty, !res.contains(pixels) { resolution = "\(pixels) (UI \(res))" }
                    displays.append(DisplayInfo(name: name, resolution: resolution, refreshRate: nil, isMain: main))
                }
            }
            info.displays = displays
        }
    }
}
