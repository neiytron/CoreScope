import Foundation
import CryptoKit

/// Connects to the privileged helper's Unix socket and keeps the latest power sample / process list.
final class HelperClient {
    enum State: Equatable {
        case notInstalled
        case connecting
        case connected(version: String, source: String)
        case unreachable(String)

        var isConnected: Bool { if case .connected = self { return true } else { return false } }

        /// One vocabulary everywhere: 설치 안 됨 / 연결 중 / 연결됨 / 응답 없음.
        var title: String {
            switch self {
            case .notInstalled: return String(localized: "설치 안 됨")
            case .connecting: return String(localized: "연결 중")
            case .connected: return String(localized: "연결됨")
            case .unreachable: return String(localized: "응답 없음")
            }
        }

        /// Technical detail for tooltips and the Settings pane.
        var detail: String? {
            switch self {
            case .connected(let version, _):
                return "v\(version)"
            case .unreachable(let reason):
                return reason
            default:
                return nil
            }
        }
    }

    private let queue = DispatchQueue(label: "app.corescope.helper-client")
    private let lock = NSLock()
    /// The Energy Model counters as this process sees them. When the helper runs powermetrics, every counter except
    /// "GPU Energy" advances only while powermetrics samples: a burst of 10–15 ms once per its period (interval + ~70 ms).
    /// Read right after each powermetrics sample, two consecutive reads span exactly the period powermetrics measured, so
    /// DRAM, the clusters and the other SoC channels can be attributed to it. Reading on our own clock instead would put
    /// 0, 1 or 2 periods into an interval (30 %+ error), so nothing is taken from these counters at any other time.
    private let energy = IOReportSampler(groups: [("Energy Model", nil)])
    /// Time from a sample's arrival to the read: powermetrics' burst is over well before its next one starts.
    private static let burstSettle: Double = 0.04
    /// Channel energies of the read taken at the previous powermetrics sample's arrival, and when that was.
    private var previousRead: (joules: [String: Double], at: Date, elapsed: Double)?
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var buffer = Data()
    private var interval: Double = 1
    private var wantsProcesses = false
    private var started = false
    private var retryScheduled = false

    private var _state: State = .notInstalled
    private var _power: HelperPowerSample?
    private var _powerReceived = Date.distantPast
    private var _processes: HelperProcessList?
    private var _processesReceived = Date.distantPast
    private var _version: String?

    var onStateChange: ((State) -> Void)?

    var state: State { lock.withLock { _state } }
    var installedVersion: String? { lock.withLock { _version } }
    var needsUpdate: Bool {
        guard let v = installedVersion else { return false }
        return v != HelperConstants.helperVersion
    }

    /// Latest power sample if it is fresh (received within ~3 intervals).
    func latestPower() -> HelperPowerSample? {
        lock.withLock {
            guard Date().timeIntervalSince(_powerReceived) < max(3, interval * 3.5) else { return nil }
            return _power
        }
    }

    func latestProcesses() -> HelperProcessList? {
        lock.withLock {
            guard Date().timeIntervalSince(_processesReceived) < max(4, interval * 4) else { return nil }
            return _processes
        }
    }

    func start(interval: Double, wantsProcesses: Bool) {
        queue.async {
            self.interval = interval
            self.wantsProcesses = wantsProcesses
            guard !self.started else { return }
            self.started = true
            self.connect()
        }
    }

    func update(interval: Double, wantsProcesses: Bool) {
        queue.async {
            guard self.interval != interval || self.wantsProcesses != wantsProcesses else { return }
            self.interval = interval
            self.wantsProcesses = wantsProcesses
            self.sendRequest()
        }
    }

    /// Forces an immediate reconnect attempt (after installing/updating the helper).
    func reconnect() {
        queue.async {
            self.disconnect()
            self.connect()
        }
    }

    private func setState(_ new: State) {
        let changed: Bool = lock.withLock {
            let changed = _state != new
            _state = new
            return changed
        }
        if changed {
            let callback = onStateChange
            DispatchQueue.main.async { callback?(new) }
        }
    }

    private func connect() {
        guard fd < 0 else { return }
        let socketExists = FileManager.default.fileExists(atPath: HelperConstants.socketPath)
        let installed = FileManager.default.fileExists(atPath: HelperConstants.launchDaemonPlistPath)
        guard socketExists else {
            setState(installed ? .unreachable(String(localized: "소켓 없음")) : .notInstalled)
            scheduleRetry()
            return
        }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { scheduleRetry(); return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        _ = withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: capacity) { strncpy($0, HelperConstants.socketPath, capacity - 1) }
        }
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0 else {
            let reason = errno == EACCES ? String(localized: "권한 없음") : String(localized: "연결 실패 \(Int(errno))")
            close(s)
            setState(installed ? .unreachable(reason) : .notInstalled)
            scheduleRetry()
            return
        }
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK)
        fd = s
        buffer.removeAll()
        setState(.connecting)
        let source = DispatchSource.makeReadSource(fileDescriptor: s, queue: queue)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        readSource = source
        source.resume()
        sendRequest()
    }

    private func disconnect() {
        resetEnergyBaseline()
        readSource?.cancel()
        readSource = nil
        if fd >= 0 { close(fd) }
        fd = -1
    }

    private func scheduleRetry() {
        guard !retryScheduled else { return }
        retryScheduled = true
        queue.asyncAfter(deadline: .now() + 3) {
            self.retryScheduled = false
            self.connect()
        }
    }

    private func sendRequest() {
        guard fd >= 0, var data = try? JSONEncoder().encode(HelperRequest(interval: interval, processes: wantsProcesses)) else { return }
        data.append(0x0A)
        _ = data.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
    }

    private func publish(_ sample: HelperPowerSample) {
        lock.withLock {
            _power = sample
            _powerReceived = Date()
        }
        if case .connected(let v, let source) = state, source != sample.source {
            setState(.connected(version: v, source: sample.source))
        }
    }

    /// A new connection or powermetrics process starts a new series: earlier reads must not be matched to its samples.
    private func resetEnergyBaseline() {
        previousRead = nil
        _ = energy?.sampleDelta()
    }

    /// Completes a powermetrics sample with what powermetrics no longer reports: DRAM, the performance and efficiency
    /// clusters and every other SoC channel, from the Energy Model counters over the same period. A sample reaches us
    /// only once powermetrics has taken its next one (its plist is delimited by the next output), so the counters match
    /// it as they stood when the previous sample arrived (measured: within ±1.2 % of powermetrics' CPU energy, under
    /// changing load). That read is used only when it directly precedes this one and its CPU energy agrees within 2 %;
    /// otherwise (first sample of a series, a lost plist, a restarted powermetrics) the sample keeps powermetrics' own
    /// figures and nothing else. CPU, its clusters and ANE then all come from that one read, so the clusters add up to
    /// the CPU total exactly; the GPU keeps powermetrics' figure.
    private func attachEnergyModel(to sample: inout HelperPowerSample) {
        let now = Date()
        guard let delta = energy?.sampleDelta() else {
            previousRead = nil
            return
        }
        var current: [String: Double] = [:]
        for channel in delta.channels where channel.format == IOReportChannel.formatSimple {
            guard !EnergyChannels.isDetailChannel(channel.name), let j = channel.joules else { continue }
            current[channel.name, default: 0] += j
        }
        let previous = previousRead
        previousRead = (current, now, sample.elapsed)
        guard let previous, let reportedCPU = sample.cpu, sample.elapsed > 0,
              // The previous arrival was one period ago: no plist lost in between, no new powermetrics process.
              now.timeIntervalSince(previous.at) < 1.5 * max(sample.elapsed, previous.elapsed) else { return }
        let joules = previous.joules
        let cpuJoules = joules.filter { EnergyChannels.isCPUTotal($0.key) }.values.reduce(0, +)
        let expected = reportedCPU * sample.elapsed
        guard cpuJoules > 0, abs(cpuJoules - expected) <= max(0.02 * expected, 0.005) else { return }
        // Every stepwise counter covers powermetrics' period; "GPU Energy" runs continuously, so the GPU keeps
        // powermetrics' figure everywhere it is shown.
        var components = joules.mapValues { $0 / sample.elapsed }
        components["GPU Energy"] = sample.gpu
        let ane = joules.filter { EnergyChannels.isANE($0.key) }.map(\.value)
        let dram = joules.filter { EnergyChannels.isDRAM($0.key) }.map(\.value)
        sample.cpu = cpuJoules / sample.elapsed
        if !ane.isEmpty { sample.ane = ane.reduce(0, +) / sample.elapsed }
        if !dram.isEmpty { sample.dram = dram.reduce(0, +) / sample.elapsed }
        sample.components = components
        sample.package = sample.cpu.map { $0 + (sample.gpu ?? 0) + (sample.ane ?? 0) }
        sample.energyModel = true
    }

    private func readAvailable() {
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n > 0 {
                buffer.append(contentsOf: chunk[0..<n])
                continue
            }
            if n == 0 || (errno != EAGAIN && errno != EWOULDBLOCK) {
                disconnect()
                setState(FileManager.default.fileExists(atPath: HelperConstants.launchDaemonPlistPath) ? .unreachable(String(localized: "연결 끊김")) : .notInstalled)
                scheduleRetry()
                return
            }
            break
        }
        let decoder = JSONDecoder()
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let envelope = try? decoder.decode(HelperEnvelope.self, from: line) else { continue }
            switch envelope.type {
            case "hello":
                if let hello = try? decoder.decode(HelperHello.self, from: line) {
                    resetEnergyBaseline()
                    lock.withLock { _version = hello.version }
                    setState(.connected(version: hello.version, source: hello.source))
                }
            case "sample":
                if let sample = try? decoder.decode(HelperPowerSample.self, from: line) {
                    if sample.source == "powermetrics" {
                        queue.asyncAfter(deadline: .now() + HelperClient.burstSettle) { [weak self] in
                            guard let self else { return }
                            var completed = sample
                            self.attachEnergyModel(to: &completed)
                            self.publish(completed)
                        }
                    } else {
                        publish(sample)
                    }
                }
            case "processes":
                if let list = try? decoder.decode(HelperProcessList.self, from: line) {
                    lock.withLock {
                        _processes = list
                        _processesReceived = Date()
                    }
                }
            default:
                break
            }
        }
    }
}

/// Installs / removes the helper as a LaunchDaemon using the standard macOS administrator prompt.
enum HelperInstaller {
    enum InstallError: LocalizedError {
        case helperMissing
        case cancelled
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .helperMissing: return String(localized: "앱 번들에서 헬퍼 실행 파일을 찾을 수 없습니다.")
            case .cancelled: return String(localized: "사용자가 설치를 취소했습니다.")
            case .failed(let message): return message
            }
        }
    }

    static var bundledHelperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/CoreScopeHelper")
    }

    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: HelperConstants.launchDaemonPlistPath)
            && FileManager.default.fileExists(atPath: HelperConstants.installedBinaryPath)
    }

    private static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func appleScriptQuote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func install(completion: @escaping (Result<Void, InstallError>) -> Void) {
        let source = bundledHelperURL
        guard let data = try? Data(contentsOf: source) else {
            completion(.failure(.helperMissing))
            return
        }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let bin = HelperConstants.installedBinaryPath
        let plistPath = HelperConstants.launchDaemonPlistPath
        let label = HelperConstants.label
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>Label</key><string>\(label)</string><key>ProgramArguments</key><array><string>\(bin)</string><string>--allow-uid</string><string>\(getuid())</string></array><key>RunAtLoad</key><true/><key>KeepAlive</key><true/><key>AssociatedBundleIdentifiers</key><array><string>\(Bundle.main.bundleIdentifier ?? "app.corescope.CoreScope")</string></array><key>StandardErrorPath</key><string>/Library/Logs/CoreScopeHelper.log</string></dict></plist>
        """
        let script = [
            "set -e",
            "/bin/mkdir -p /Library/PrivilegedHelperTools",
            "/bin/launchctl bootout system/\(label) >/dev/null 2>&1 || true",
            "/bin/cp -f \(shellQuote(source.path)) \(bin)",
            "/usr/sbin/chown root:wheel \(bin)",
            "/bin/chmod 755 \(bin)",
            "test \"$(/usr/bin/shasum -a 256 \(bin) | /usr/bin/cut -d ' ' -f 1)\" = \(hash) || { /bin/rm -f \(bin); echo 'helper checksum mismatch' >&2; exit 3; }",
            "/usr/bin/printf '%s' \(shellQuote(plist)) > \(plistPath)",
            "/usr/sbin/chown root:wheel \(plistPath)",
            "/bin/chmod 644 \(plistPath)",
            "for i in 1 2 3 4 5 6; do /bin/launchctl bootstrap system \(plistPath) && exit 0; sleep 1; done",
            "exit 1",
        ].joined(separator: "\n")
        let prompt = String(localized: "CoreScope가 권한 헬퍼를 설치하려고 합니다.")
        runPrivileged(script: script, prompt: prompt, completion: completion)
    }

    static func uninstall(completion: @escaping (Result<Void, InstallError>) -> Void) {
        let script = [
            "/bin/launchctl bootout system/\(HelperConstants.label) >/dev/null 2>&1 || true",
            "/bin/rm -f \(HelperConstants.launchDaemonPlistPath) \(HelperConstants.installedBinaryPath) \(HelperConstants.socketPath)",
        ].joined(separator: "\n")
        runPrivileged(script: script, prompt: String(localized: "CoreScope 권한 헬퍼를 제거합니다."), completion: completion)
    }

    private static func runPrivileged(script: String, prompt: String, completion: @escaping (Result<Void, InstallError>) -> Void) {
        let appleScript = "do shell script \(appleScriptQuote(script)) with prompt \(appleScriptQuote(prompt)) with administrator privileges"
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", appleScript]
            let errPipe = Pipe()
            process.standardError = errPipe
            process.standardOutput = FileHandle.nullDevice
            var result: Result<Void, InstallError>
            do {
                try process.run()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let message = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if process.terminationStatus == 0 {
                    result = .success(())
                } else if message.contains("-128") {
                    result = .failure(.cancelled)
                } else {
                    result = .failure(.failed(message.isEmpty ? String(localized: "설치 스크립트가 실패했습니다 (코드 \(Int(process.terminationStatus))).") : message))
                }
            } catch {
                result = .failure(.failed(error.localizedDescription))
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}
