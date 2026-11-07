import Foundation
import IOKit
import IOKit.ps
import SystemConfiguration

// MARK: - Network (64-bit interface counters via NET_RT_IFLIST2)

final class NetworkReader {
    private var previous: [String: (rx: UInt64, tx: UInt64)] = [:]
    private var previousTime = Date()
    private var displayNames: [String: String] = [:]
    private var namesLoaded = Date.distantPast
    private var cachedAddresses: [String: [String]] = [:]
    private var addressesLoaded = Date.distantPast

    private func refreshDisplayNames() {
        guard Date().timeIntervalSince(namesLoaded) > 60 else { return }
        namesLoaded = Date()
        var names: [String: String] = [:]
        for interface in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] {
            if let bsd = SCNetworkInterfaceGetBSDName(interface) as String?,
               let name = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String? {
                names[bsd] = name
            }
        }
        displayNames = names
    }

    private static func isPhysical(_ name: String) -> Bool {
        let excluded = ["lo", "utun", "awdl", "llw", "bridge", "gif", "stf", "anpi", "ap", "ipsec", "XHC", "vmenet", "pktap"]
        return !excluded.contains { name.hasPrefix($0) }
    }

    private func counters() -> [String: (rx: UInt64, tx: UInt64, up: Bool)] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return [:] }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return [:] }
        var result: [String: (UInt64, UInt64, Bool)] = [:]
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let msg = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var nameBuffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                    if if_indextoname(UInt32(msg.ifm_index), &nameBuffer) != nil {
                        let name = String(cString: nameBuffer)
                        let up = (msg.ifm_flags & IFF_UP) != 0 && (msg.ifm_flags & IFF_RUNNING) != 0
                        result[name] = (msg.ifm_data.ifi_ibytes, msg.ifm_data.ifi_obytes, up)
                    }
                }
                offset += Int(header.ifm_msglen)
            }
        }
        return result
    }

    private func addresses() -> [String: [String]] {
        var result: [String: [String]] = [:]
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return result }
        defer { freeifaddrs(head) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }
            guard let addr = ifa.pointee.ifa_addr else { continue }
            let family = Int32(addr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let len = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
            guard getnameinfo(addr, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let address = String(cString: host)
            if address.hasPrefix("fe80") { continue } // skip link-local IPv6
            let name = String(cString: ifa.pointee.ifa_name)
            result[name, default: []].append(address)
        }
        return result
    }

    func read() -> NetworkSample {
        let now = Date()
        let dt = max(0.001, now.timeIntervalSince(previousTime))
        let current = counters()
        if now.timeIntervalSince(addressesLoaded) > 10 {
            cachedAddresses = addresses()
            addressesLoaded = now
        }
        let addrs = cachedAddresses
        refreshDisplayNames()
        var sample = NetworkSample()
        var interfaces: [NetworkInterfaceSample] = []
        for (name, value) in current where NetworkReader.isPhysical(name) {
            var rxRate = 0.0, txRate = 0.0
            if let prev = previous[name] {
                rxRate = value.rx >= prev.rx ? Double(value.rx - prev.rx) / dt : 0
                txRate = value.tx >= prev.tx ? Double(value.tx - prev.tx) / dt : 0
            }
            let addressList = addrs[name] ?? []
            // Skip interfaces that have never carried traffic and have no address (idle Thunderbolt ports etc.).
            guard !addressList.isEmpty || value.rx + value.tx > 64 * 1024 else { continue }
            let display = displayNames[name].map { "\($0) (\(name))" } ?? name
            interfaces.append(NetworkInterfaceSample(id: name, displayName: display, rxRate: rxRate, txRate: txRate,
                                                     rxTotal: value.rx, txTotal: value.tx,
                                                     addresses: addressList, isUp: value.up))
            sample.rxRate += rxRate
            sample.txRate += txRate
        }
        previous = current.mapValues { ($0.rx, $0.tx) }
        previousTime = now
        sample.interfaces = interfaces.sorted { ($0.rxTotal + $0.txTotal) > ($1.rxTotal + $1.txTotal) }
        return sample
    }
}

// MARK: - Disk I/O (IOBlockStorageDriver statistics)

final class DiskReader {
    private var previous: (read: UInt64, write: UInt64, readOps: UInt64, writeOps: UInt64)?
    private var previousTime = Date()

    private func totals() -> (read: UInt64, write: UInt64, readOps: UInt64, writeOps: UInt64) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else {
            return (0, 0, 0, 0)
        }
        defer { IOObjectRelease(iterator) }
        var r: UInt64 = 0, w: UInt64 = 0, ro: UInt64 = 0, wo: UInt64 = 0
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let stats = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            r += (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            w += (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            ro += (stats["Operations (Read)"] as? NSNumber)?.uint64Value ?? 0
            wo += (stats["Operations (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        return (r, w, ro, wo)
    }

    func read() -> DiskSample {
        let now = Date()
        let current = totals()
        defer {
            previous = current
            previousTime = now
        }
        guard let prev = previous else { return DiskSample() }
        let dt = max(0.001, now.timeIntervalSince(previousTime))
        func rate(_ a: UInt64, _ b: UInt64) -> Double { a >= b ? Double(a - b) / dt : 0 }
        return DiskSample(readRate: rate(current.read, prev.read), writeRate: rate(current.write, prev.write),
                          readOpsRate: rate(current.readOps, prev.readOps), writeOpsRate: rate(current.writeOps, prev.writeOps))
    }
}

enum VolumeReader {
    static func read() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                      .volumeAvailableCapacityKey, .volumeIsInternalKey, .volumeIsRootFileSystemKey,
                                      .volumeLocalizedFormatDescriptionKey, .volumeIsBrowsableKey]
        guard let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) else {
            return []
        }
        var volumes: [VolumeInfo] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.volumeIsBrowsable ?? true,
                  let total = values.volumeTotalCapacity, total > 0 else { continue }
            // "Important usage" includes purgeable space on APFS but reports 0 on file systems that don't support it (ExFAT, SMB).
            let important = values.volumeAvailableCapacityForImportantUsage ?? 0
            let basic = Int64(values.volumeAvailableCapacity ?? 0)
            let available = max(important, basic)
            volumes.append(VolumeInfo(path: url.path, name: values.volumeName ?? url.lastPathComponent,
                                      total: Int64(total), available: available,
                                      isInternal: values.volumeIsInternal ?? false,
                                      isRoot: values.volumeIsRootFileSystem ?? false,
                                      format: values.volumeLocalizedFormatDescription ?? ""))
        }
        return volumes.sorted { ($0.isRoot ? 0 : 1, $0.name) < ($1.isRoot ? 0 : 1, $1.name) }
    }
}

// MARK: - Battery (AppleSmartBattery)

enum BatteryReader {
    static func read() -> BatterySample? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any],
              (dict["BatteryInstalled"] as? Bool) ?? true else { return nil }
        func int(_ key: String) -> Int? { (dict[key] as? NSNumber)?.intValue }
        let rawCurrent = int("AppleRawCurrentCapacity")
        let rawMax = int("AppleRawMaxCapacity") ?? int("NominalChargeCapacity")
        var percent: Double
        if let current = int("CurrentCapacity"), let max = int("MaxCapacity"), max > 0 {
            percent = Double(current) / Double(max)
        } else if let rawCurrent, let rawMax, rawMax > 0 {
            percent = Double(rawCurrent) / Double(rawMax)
        } else {
            return nil
        }
        percent = min(1, max(0, percent))
        let adapter = dict["AdapterDetails"] as? [String: Any]
        let amperage = (dict["InstantAmperage"] as? NSNumber ?? dict["Amperage"] as? NSNumber)
            .map { Double(Int64(truncatingIfNeeded: $0.int64Value)) / 1000 }
        return BatterySample(
            percent: percent,
            isCharging: (dict["IsCharging"] as? Bool) ?? false,
            externalConnected: (dict["ExternalConnected"] as? Bool) ?? false,
            fullyCharged: (dict["FullyCharged"] as? Bool) ?? false,
            cycleCount: int("CycleCount"),
            designCapacity: int("DesignCapacity"),
            maxCapacity: rawMax,
            currentCapacity: rawCurrent,
            temperature: int("Temperature").map { Double($0) / 100 },
            voltage: int("Voltage").map { Double($0) / 1000 },
            amperage: amperage,
            timeRemaining: int("TimeRemaining").flatMap { $0 > 0 && $0 < 65535 ? $0 : nil },
            adapterWatts: (adapter?["Watts"] as? NSNumber)?.intValue,
            adapterName: adapter?["Name"] as? String
        )
    }
}
