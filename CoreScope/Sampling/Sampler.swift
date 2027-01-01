import Foundation

/// Runs every reader on a background queue at the configured interval and publishes snapshots.
final class Sampler {
    let info: StaticSystemInfo
    let helper = HelperClient()
    var onSnapshot: ((Snapshot) -> Void)?

    private let queue = DispatchQueue(label: "app.corescope.sampler", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var interval: Double
    private var wantsProcesses = false
    private var detailMode = false
    private var pinnedSMCKeys: Set<String> = []
    private var lastHID: [SensorReading] = []
    private var tickCount = 0

    private var cpu: CPULoadReader!
    private var memory: MemoryReader!
    private var gpu: GPUStatsReader!
    private var clocks: ClockReader!
    private var smc: SMCSensorReader!
    private var hid: HIDSensorReader!
    private var network: NetworkReader!
    private var disk: DiskReader!
    private var volumes: [VolumeInfo] = []
    private var battery: BatterySample?

    init(info: StaticSystemInfo, interval: Double) {
        self.info = info
        self.interval = interval
    }

    func start() {
        queue.async {
            self.cpu = CPULoadReader()
            self.memory = MemoryReader()
            self.gpu = GPUStatsReader()
            self.clocks = ClockReader(info: self.info)
            self.smc = SMCSensorReader(chipName: self.info.chipName)
            self.hid = HIDSensorReader()
            self.network = NetworkReader()
            self.disk = DiskReader()
            _ = self.cpu.read()
            _ = self.memory.read()
            _ = self.network.read()
            _ = self.disk.read()
            self.volumes = VolumeReader.read()
            self.battery = BatteryReader.read()
            self.helper.start(interval: self.interval, wantsProcesses: self.wantsProcesses)
            self.schedule()
        }
    }

    func setInterval(_ seconds: Double) {
        queue.async {
            guard abs(seconds - self.interval) > 0.001 else { return }
            self.interval = seconds
            self.helper.update(interval: seconds, wantsProcesses: self.wantsProcesses)
            self.schedule()
        }
    }

    /// Full-rate sampling of every SMC/HID sensor (while the Sensors or Power page is visible).
    func setDetailMode(_ enabled: Bool) {
        queue.async { self.detailMode = enabled }
    }

    /// SMC keys shown in the menu bar must be refreshed every tick.
    func setPinnedSensors(_ ids: [String]) {
        let keys = Set(ids.compactMap { $0.hasPrefix("smc.") ? String($0.dropFirst(4)) : nil })
        queue.async { self.pinnedSMCKeys = keys }
    }

    func setWantsProcesses(_ wants: Bool) {
        queue.async {
            guard wants != self.wantsProcesses else { return }
            self.wantsProcesses = wants
            self.helper.update(interval: self.interval, wantsProcesses: wants)
        }
    }

    private func schedule() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + min(interval, 1.0), repeating: interval, leeway: .milliseconds(30))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    /// CORESCOPE_PROFILE=1 prints per-stage thread CPU time of each tick to stdout.
    private let profiling = ProcessInfo.processInfo.environment["CORESCOPE_PROFILE"] != nil
    private var profileMarks: [(String, Double)] = []

    private static func threadCPUTime() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
    }

    private func mark(_ stage: String) {
        if profiling { profileMarks.append((stage, Sampler.threadCPUTime())) }
    }

    private func flushProfile() {
        guard profiling, profileMarks.count > 1 else { return }
        var parts: [String] = []
        for i in 1..<profileMarks.count {
            parts.append(String(format: "%@ %.2fms", profileMarks[i].0, (profileMarks[i].1 - profileMarks[i - 1].1) * 1000))
        }
        let total = (profileMarks.last!.1 - profileMarks.first!.1) * 1000
        print(String(format: "[profile] total %.2fms | ", total) + parts.joined(separator: " | "))
        profileMarks.removeAll()
    }

    private static func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    private func tick() {
        tickCount += 1
        var s = Snapshot()
        s.timestamp = Date()
        s.interval = interval
        var m: [String: Double] = [:]
        m.reserveCapacity(512)

        mark("start")
        // --- Sensors (needed for temperatures below)
        // Everything is read every tick while a detail page is open; otherwise non-core sensors refresh every 5 s.
        let full = detailMode || tickCount % 5 == 1
        let (smcSensors, fans) = smc.read(full: full, pinned: pinnedSMCKeys)
        mark("smc")
        let smcHasCPUTemps = smcSensors.contains { $0.kind == .temperature && SensorGroup.cpuGroups.contains($0.group) }
        if full || !smcHasCPUTemps || lastHID.isEmpty { lastHID = hid.read() }
        let hidSensors = lastHID
        mark("hid")
        s.sensors = smcSensors + hidSensors
        s.fans = fans
        func temps(_ group: SensorGroup, from sensors: [SensorReading]) -> [Double] {
            sensors.filter { $0.kind == .temperature && $0.group == group }.map(\.value)
        }
        let cpuSource = smcHasCPUTemps ? smcSensors : hidSensors
        let kindTemps: [CoreKind: [Double]] = [
            .superCore: temps(.cpuSuper, from: cpuSource),
            .performance: temps(.cpuPerformance, from: cpuSource),
            .efficiency: temps(.cpuEfficiency, from: cpuSource),
        ]
        let cpuTemps = kindTemps.values.flatMap { $0 } + temps(.cpu, from: smcSensors)
        var gpuTemps = temps(.gpu, from: smcSensors)
        if gpuTemps.isEmpty { gpuTemps = temps(.gpu, from: hidSensors) }

        // --- CPU
        let loads = cpu.read()
        mark("cpu")
        let clock = clocks.read()
        mark("ioreport")
        var cpuSample = CPUSample()
        for core in info.cores {
            let load = core.id < loads.count ? loads[core.id] : .zero
            cpuSample.cores.append(CoreSample(id: core.id, kind: core.kind, load: load, frequency: clock?.cores[core.id]))
            m[MetricKey.core(core.id)] = load.total * 100
            if let mhz = clock?.cores[core.id]?.mhz { m[MetricKey.coreFreq(core.id)] = mhz }
        }
        if !loads.isEmpty {
            let n = Double(loads.count)
            cpuSample.total = CoreLoad(user: loads.map(\.user).reduce(0, +) / n,
                                       system: loads.map(\.system).reduce(0, +) / n,
                                       nice: loads.map(\.nice).reduce(0, +) / n,
                                       idle: loads.map(\.idle).reduce(0, +) / n)
        }
        cpuSample.loadAverage = cpu.loadAverage()
        (cpuSample.processCount, cpuSample.threadCount) = cpu.taskCounts()
        cpuSample.uptime = Date().timeIntervalSince(info.bootTime)
        cpuSample.temperatureAvg = Sampler.mean(cpuTemps)
        cpuSample.temperatureMax = cpuTemps.max()

        // --- Power
        var power = PowerSample()
        for sensor in smcSensors where sensor.kind == .power {
            switch sensor.key {
            case "PSTR": power.systemTotal = sensor.value
            case "PDTR": power.dcIn = sensor.value
            case "PPBR": power.battery = sensor.value
            default: break
            }
        }
        power.gpu = clock?.gpuPower
        if let hp = helper.latestPower() {
            power.source = .helper(hp.source)
            power.cpu = hp.cpu
            power.ane = hp.ane
            power.dram = hp.dram
            power.gpu = hp.gpu ?? power.gpu
            power.energyModel = hp.source != "powermetrics" || hp.energyModel == true
            power.gpuFromPowermetrics = hp.source == "powermetrics" && hp.gpu != nil
            power.package = hp.package
            power.components = hp.components.map { PowerComponent(name: $0.key, watts: $0.value) }
                .sorted { $0.watts > $1.watts }
            for cluster in info.clusters {
                if let w = cluster.energyChannel.flatMap({ hp.components[$0] }) { power.clusters[cluster.id] = w }
            }
            for kind in info.coreKinds {
                let clusters = info.clusters.filter { $0.kind == kind }
                let watts = clusters.compactMap { power.clusters[$0.id] }
                if watts.count == clusters.count {
                    power.coreKinds[kind] = watts.reduce(0, +)
                } else if let w = clusters.first?.channelPrefix.flatMap({ hp.components[$0] }) {
                    power.coreKinds[kind] = w // one channel for the whole tier
                }
            }
        }
        cpuSample.power = power.cpu

        // Clusters
        for cluster in info.clusters {
            let members = cpuSample.cores.filter { cluster.coreIDs.contains($0.id) }
            let usage = members.isEmpty ? 0 : members.map(\.load.total).reduce(0, +) / Double(members.count)
            let sameKind = info.clusters.filter { $0.kind == cluster.kind }.count
            var sample = ClusterSample(id: cluster.id, kind: cluster.kind, name: cluster.name, usage: usage,
                                       frequency: clock?.clusters[cluster.id])
            sample.power = power.clusters[cluster.id]
            // Per-cluster temperatures are only attributable when the chip has one cluster of that kind.
            if sameKind == 1, let t = kindTemps[cluster.kind] {
                sample.temperatureAvg = Sampler.mean(t)
                sample.temperatureMax = t.max()
            }
            cpuSample.clusters.append(sample)
            m[MetricKey.clusterUsage(cluster.id)] = usage * 100
            if let mhz = sample.frequency?.mhz { m[MetricKey.clusterFreq(cluster.id)] = mhz }
            if let w = sample.power { m[MetricKey.clusterPower(cluster.id)] = w }
        }
        for (kind, values) in kindTemps { if let t = Sampler.mean(values) { m[MetricKey.kindTemp(kind)] = t } }
        s.cpu = cpuSample
        m[MetricKey.cpuTotal] = cpuSample.total.total * 100
        m[MetricKey.cpuUser] = cpuSample.total.user * 100
        m[MetricKey.cpuSystem] = (cpuSample.total.system + cpuSample.total.nice) * 100
        if let t = cpuSample.temperatureAvg { m[MetricKey.cpuTempAvg] = t }
        if let t = cpuSample.temperatureMax { m[MetricKey.cpuTempMax] = t }
        if let w = power.cpu { m[MetricKey.cpuPower] = w }

        mark("assemble")
        // --- GPU
        let g = gpu.read()
        mark("gpu")
        var gpuSample = GPUSample()
        gpuSample.utilization = g.device
        gpuSample.renderer = g.renderer
        gpuSample.tiler = g.tiler
        gpuSample.memoryInUse = g.inUse
        gpuSample.memoryAllocated = g.allocated
        gpuSample.frequency = clock?.gpu
        gpuSample.power = power.gpu
        gpuSample.temperatureAvg = Sampler.mean(gpuTemps)
        gpuSample.temperatureMax = gpuTemps.max()
        s.gpu = gpuSample
        if let v = g.device { m[MetricKey.gpuUtil] = v * 100 }
        if let v = g.renderer { m[MetricKey.gpuRenderer] = v * 100 }
        if let v = g.tiler { m[MetricKey.gpuTiler] = v * 100 }
        if let mhz = clock?.gpu?.mhz { m[MetricKey.gpuFreq] = mhz } else if clock?.gpu != nil { m[MetricKey.gpuFreq] = 0 }
        if let t = gpuSample.temperatureAvg { m[MetricKey.gpuTempAvg] = t }
        if let t = gpuSample.temperatureMax { m[MetricKey.gpuTempMax] = t }
        if let w = power.gpu { m[MetricKey.gpuPower] = w }
        if let b = g.inUse { m[MetricKey.gpuMemory] = Double(b) }

        // --- Memory
        let mem = memory.read()
        mark("memory")
        s.memory = mem
        m[MetricKey.memUsedPct] = mem.usedFraction * 100
        m[MetricKey.memUsed] = Double(mem.used)
        m[MetricKey.memApp] = Double(mem.app)
        m[MetricKey.memWired] = Double(mem.wired)
        m[MetricKey.memCompressed] = Double(mem.compressed)
        m[MetricKey.memCached] = Double(mem.cached)
        m[MetricKey.swapUsed] = Double(mem.swapUsed)
        if let a = mem.availablePercent {
            m[MetricKey.memAvailablePct] = a
            m[MetricKey.memPressurePct] = 100 - a
        }

        // --- Power metrics
        s.power = power
        if let w = power.systemTotal { m[MetricKey.powerSystem] = w }
        if let w = power.dcIn { m[MetricKey.powerDCIn] = w }
        if let w = power.battery { m[MetricKey.powerBattery] = w }
        if let w = power.package { m[MetricKey.powerPackage] = w }
        if let w = power.ane { m[MetricKey.powerANE] = w }
        if let w = power.dram { m[MetricKey.powerDRAM] = w }

        // --- Fans
        for fan in fans { if let rpm = fan.rpm { m[MetricKey.fan(fan.id)] = rpm } }

        // --- Network & disk
        s.network = network.read()
        mark("network")
        s.disk = disk.read()
        mark("disk")
        m[MetricKey.netRx] = s.network.rxRate
        m[MetricKey.netTx] = s.network.txRate
        m[MetricKey.diskRead] = s.disk.readRate
        m[MetricKey.diskWrite] = s.disk.writeRate

        if tickCount % 15 == 0 { volumes = VolumeReader.read() }
        s.volumes = volumes
        if tickCount % 5 == 0 { battery = BatteryReader.read() }
        s.battery = battery
        if let b = battery { m[MetricKey.batteryPercent] = b.percent * 100 }

        // --- Processes (full list from the privileged helper)
        if wantsProcesses, let list = helper.latestProcesses() {
            s.processes = list.items.map {
                ProcessSample(id: $0.pid, name: $0.name, user: $0.user, cpu: $0.cpu, memory: $0.memory, threads: $0.threads)
            }
        }

        s.thermalPressure = ThermalPressure(rawValue: Int(cs_thermal_pressure_level())) ?? .unknown

        for sensor in s.sensors { m[MetricKey.sensor(sensor.id)] = sensor.value }
        s.metrics = m
        mark("finish")
        flushProfile()

        let snapshot = s
        DispatchQueue.main.async { [weak self] in self?.onSnapshot?(snapshot) }
    }
}
