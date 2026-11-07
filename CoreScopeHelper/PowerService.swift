import Foundation

func helperLog(_ message: String) {
    let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(message)\n"
    FileHandle.standardError.write(line.data(using: .utf8)!)
}

/// Produces power samples from the Energy Model IOReport group (read as root), falling back to Apple's
/// `powermetrics` tool when the counters are not refreshed for this process.
final class PowerService {
    enum Mode: String { case ioreport, powermetrics }

    private let queue: DispatchQueue
    private(set) var mode: Mode = .ioreport
    var onSample: ((HelperPowerSample) -> Void)?

    private var energy: IOReportSampler?
    private var timer: DispatchSourceTimer?
    private var powermetrics: PowermetricsRunner?
    private var interval: Double = 1.0
    private var running = false
    private var staleStreak = 0

    init(queue: DispatchQueue) {
        self.queue = queue
        energy = IOReportSampler(groups: [("Energy Model", nil)])
        mode = energyCountersAreLive() ? .ioreport : .powermetrics
        helperLog("power source: \(mode.rawValue)")
    }

    /// The CPU always consumes energy, so a zero CPU delta means the counters are not refreshed for us.
    /// Requires several consecutive advancing intervals so a one-off refresh by another process is not mistaken for live data.
    private func energyCountersAreLive() -> Bool {
        guard let energy else { return false }
        _ = energy.sampleDelta()
        var consecutive = 0
        for _ in 0..<4 {
            usleep(400_000)
            guard let delta = energy.sampleDelta() else { continue }
            let cpu = delta.channels
                .filter { EnergyChannels.isCPUTotal($0.name) }
                .compactMap { $0.joules }
                .reduce(0, +)
            consecutive = cpu > 0 ? consecutive + 1 : 0
            if consecutive >= 3 { return true }
        }
        return false
    }

    func start(interval: Double) {
        let clamped = max(0.25, min(10, interval))
        if running && abs(clamped - self.interval) < 0.001 { return }
        stop()
        self.interval = clamped
        running = true
        switch mode {
        case .ioreport: startIOReportTimer()
        case .powermetrics: startPowermetrics()
        }
    }

    func stop() {
        running = false
        timer?.cancel()
        timer = nil
        powermetrics?.stop()
        powermetrics = nil
    }

    // MARK: IOReport

    private func startIOReportTimer() {
        _ = energy?.sampleDelta() // prime
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(20))
        t.setEventHandler { [weak self] in self?.ioreportTick() }
        timer = t
        t.resume()
    }

    private func ioreportTick() {
        guard let energy, let delta = energy.sampleDelta(), delta.elapsed > 0 else { return }
        var components: [String: Double] = [:]
        var cpu = 0.0, cpuSeen = false
        var gpuEnergy: Double?, gpuModel: Double?
        var ane = 0.0, aneSeen = false
        var dram: Double?
        for ch in delta.channels where ch.format == IOReportChannel.formatSimple {
            guard !EnergyChannels.isDetailChannel(ch.name), let joules = ch.joules else { continue }
            let watts = joules / delta.elapsed
            components[ch.name, default: 0] += watts
            if EnergyChannels.isCPUTotal(ch.name) {
                cpu += watts; cpuSeen = true
            } else if ch.name == "GPU Energy" {
                gpuEnergy = (gpuEnergy ?? 0) + watts
            } else if ch.name == "GPU" {
                gpuModel = watts
            } else if EnergyChannels.isANE(ch.name) {
                ane += watts; aneSeen = true
            } else if EnergyChannels.isDRAM(ch.name) {
                dram = (dram ?? 0) + watts
            }
        }
        // Stale counters: report nothing rather than 0 W, and fall back to powermetrics if it persists.
        if cpuSeen && cpu <= 0 {
            staleStreak += 1
            if staleStreak >= 5 {
                helperLog("energy counters stopped updating; switching to powermetrics")
                stop()
                mode = .powermetrics
                running = true
                startPowermetrics()
            }
            return
        }
        if staleStreak > 0 {
            // The first delta after a stale period holds energy from several intervals; skip it.
            staleStreak = 0
            return
        }
        let gpu = gpuEnergy ?? gpuModel
        let sample = HelperPowerSample(
            timestamp: Date().timeIntervalSince1970,
            elapsed: delta.elapsed,
            source: Mode.ioreport.rawValue,
            cpu: cpuSeen ? cpu : nil,
            gpu: gpu,
            ane: aneSeen ? ane : nil,
            dram: dram,
            package: cpuSeen ? cpu + (gpu ?? 0) + (aneSeen ? ane : 0) : nil,
            components: components
        )
        onSample?(sample)
    }

    // MARK: powermetrics

    private func startPowermetrics() {
        let runner = PowermetricsRunner(queue: queue, interval: interval)
        runner.onSample = { [weak self] sample in self?.onSample?(sample) }
        runner.start()
        powermetrics = runner
    }
}

/// Runs `/usr/bin/powermetrics -f plist` and parses its NUL-separated property list stream.
final class PowermetricsRunner {
    private let queue: DispatchQueue
    private let interval: Double
    private var process: Process?
    private var buffer = Data()
    var onSample: ((HelperPowerSample) -> Void)?

    init(queue: DispatchQueue, interval: Double) {
        self.queue = queue
        self.interval = interval
    }

    private var wanted = false
    private var generation = 0

    func start() {
        wanted = true
        generation += 1
        launch(generation: generation)
    }

    private func launch(generation: Int) {
        guard wanted, generation == self.generation else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/powermetrics")
        p.arguments = ["--samplers", "cpu_power,gpu_power", "-i", String(Int(interval * 1000)), "-f", "plist"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                // EOF: powermetrics exited. Detach (otherwise the handler fires continuously) and retry later.
                handle.readabilityHandler = nil
                self?.queue.asyncAfter(deadline: .now() + 5) { self?.launch(generation: generation) }
                return
            }
            self?.queue.async { self?.consume(data) }
        }
        do {
            try p.run()
            process = p
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            helperLog("failed to start powermetrics: \(error)")
            queue.asyncAfter(deadline: .now() + 10) { [weak self] in self?.launch(generation: generation) }
        }
    }

    func stop() {
        wanted = false
        generation += 1
        if let p = process, p.isRunning { p.terminate() }
        process = nil
        buffer.removeAll()
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let idx = buffer.firstIndex(of: 0) {
            let chunk = buffer[buffer.startIndex..<idx]
            buffer.removeSubrange(buffer.startIndex...idx)
            parse(Data(chunk))
        }
    }

    private func parse(_ chunk: Data) {
        guard !chunk.isEmpty,
              let plist = (try? PropertyListSerialization.propertyList(from: chunk, format: nil)) as? [String: Any]
        else { return }
        let elapsed = (plist["elapsed_ns"] as? NSNumber).map { $0.doubleValue / 1e9 } ?? interval
        let processor = plist["processor"] as? [String: Any] ?? [:]
        func watts(_ powerKey: String, _ energyKey: String) -> Double? {
            if let mw = (processor[powerKey] as? NSNumber)?.doubleValue { return mw / 1000 }
            if let mj = (processor[energyKey] as? NSNumber)?.doubleValue, elapsed > 0 { return mj / 1000 / elapsed }
            return nil
        }
        let cpu = watts("cpu_power", "cpu_energy")
        var gpu = watts("gpu_power", "gpu_energy")
        if gpu == nil, let g = plist["gpu"] as? [String: Any], let mj = (g["gpu_energy"] as? NSNumber)?.doubleValue, elapsed > 0 {
            gpu = mj / 1000 / elapsed
        }
        let ane = watts("ane_power", "ane_energy")
        let combined = (processor["combined_power"] as? NSNumber).map { $0.doubleValue / 1000 }
        var components: [String: Double] = [:]
        if let cpu { components["CPU Energy"] = cpu }
        if let gpu { components["GPU Energy"] = gpu }
        if let ane { components["ANE"] = ane }
        let sample = HelperPowerSample(
            timestamp: Date().timeIntervalSince1970,
            elapsed: elapsed,
            source: PowerService.Mode.powermetrics.rawValue,
            cpu: cpu, gpu: gpu, ane: ane, dram: nil,
            package: combined ?? cpu.map { $0 + (gpu ?? 0) + (ane ?? 0) },
            components: components
        )
        onSample?(sample)
    }
}
