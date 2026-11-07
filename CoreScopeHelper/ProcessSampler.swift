import Foundation

/// Samples every process on the system (requires root for processes owned by other users).
final class ProcessSampler {
    private var previousCPU: [pid_t: UInt64] = [:]
    private var previousWall: UInt64 = 0
    private var userNames: [uid_t: String] = [:]
    private let numer: Double
    private let denom: Double

    init() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        numer = Double(tb.numer)
        denom = Double(tb.denom)
    }

    private func ticksToNanos(_ ticks: UInt64) -> UInt64 { UInt64(Double(ticks) * numer / denom) }

    func sample() -> [HelperProcessInfo] {
        let estimated = proc_listallpids(nil, 0)
        guard estimated > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimated) + 128)
        let count = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
        }
        guard count > 0 else { return [] }

        let wall = ticksToNanos(mach_absolute_time())
        let wallDelta = previousWall > 0 ? Double(wall - previousWall) : 0
        var current: [pid_t: UInt64] = [:]
        var result: [HelperProcessInfo] = []
        result.reserveCapacity(Int(count))

        for pid in pids.prefix(Int(count)) where pid >= 0 {
            var usage = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &usage) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard ok == 0 else { continue }
            // On Apple Silicon these times are in Mach absolute time units.
            let cpuNanos = ticksToNanos(usage.ri_user_time + usage.ri_system_time)
            current[pid] = cpuNanos
            var cpuPercent = 0.0
            if wallDelta > 0, let prev = previousCPU[pid], cpuNanos >= prev {
                cpuPercent = Double(cpuNanos - prev) / wallDelta * 100
            }

            var task = proc_taskinfo()
            let taskSize = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, Int32(MemoryLayout<proc_taskinfo>.size))
            var bsd = proc_bsdinfo()
            let bsdSize = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.size))

            result.append(HelperProcessInfo(
                pid: pid,
                name: processName(pid: pid, bsd: bsdSize > 0 ? bsd : nil),
                user: bsdSize > 0 ? userName(bsd.pbi_uid) : "?",
                cpu: cpuPercent,
                memory: usage.ri_phys_footprint,
                threads: taskSize > 0 ? task.pti_threadnum : 0
            ))
        }
        previousCPU = current
        previousWall = wall
        return result
    }

    private func processName(pid: pid_t, bsd: proc_bsdinfo?) -> String {
        if pid == 0 { return "kernel_task" }
        var pathBuffer = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)) > 0 {
            let path = String(cString: pathBuffer)
            let last = (path as NSString).lastPathComponent
            if !last.isEmpty { return last }
        }
        var nameBuffer = [CChar](repeating: 0, count: 256)
        if proc_name(pid, &nameBuffer, UInt32(nameBuffer.count)) > 0 {
            return String(cString: nameBuffer)
        }
        if var bsd {
            return withUnsafePointer(to: &bsd.pbi_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) * 2) { String(cString: $0) }
            }
        }
        return "pid \(pid)"
    }

    private func userName(_ uid: uid_t) -> String {
        if let cached = userNames[uid] { return cached }
        var name = String(uid)
        if let pw = getpwuid(uid), let cName = pw.pointee.pw_name {
            name = String(cString: cName)
        }
        userNames[uid] = name
        return name
    }
}
