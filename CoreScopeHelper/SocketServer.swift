import Foundation

/// Unix-domain socket server. Only the user the helper was installed for (and root) may connect.
/// Sampling runs only while at least one client is connected.
final class SocketServer {
    private final class Client {
        let fd: Int32
        var source: DispatchSourceRead?
        var writeSource: DispatchSourceWrite?
        var buffer = Data()
        /// Bytes not yet accepted by the (non-blocking) socket; messages can be ~100 KB (process lists).
        var outbox = Data()
        var interval: Double = 1.0
        var wantsProcesses = false
        var closed = false
        init(fd: Int32) { self.fd = fd }
    }

    /// A client that falls this far behind is disconnected (it reconnects and resumes cleanly).
    private let maxOutbox = 8 * 1024 * 1024

    private let path: String
    private let allowUID: uid_t?
    private let queue: DispatchQueue
    private let power: PowerService
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var clients: [Int32: Client] = [:]
    private let encoder = JSONEncoder()
    private let processSampler = ProcessSampler()
    private var processTimer: DispatchSourceTimer?
    private var processInterval: Double = 0

    init(path: String, allowUID: uid_t?, queue: DispatchQueue, power: PowerService) {
        self.path = path
        self.allowUID = allowUID
        self.queue = queue
        self.power = power
        power.onSample = { [weak self] sample in self?.broadcast(sample) }
    }

    func start() -> Bool {
        guard path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            helperLog("socket path too long: \(path)")
            return false
        }
        unlink(path)
        listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFD >= 0 else { helperLog("socket() failed: \(errno)"); return false }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        _ = withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: capacity) { strncpy($0, path, capacity - 1) }
        }
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { helperLog("bind() failed: \(errno)"); return false }
        if let allowUID {
            chown(path, allowUID, 0)
            chmod(path, 0o600)
        } else {
            chmod(path, 0o600)
        }
        guard listen(listenFD, 8) == 0 else { helperLog("listen() failed: \(errno)"); return false }
        let src = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: queue)
        src.setEventHandler { [weak self] in self?.acceptClient() }
        acceptSource = src
        src.resume()
        helperLog("listening on \(path) (allowed uid: \(allowUID.map(String.init) ?? "root only"))")
        return true
    }

    private func acceptClient() {
        let fd = accept(listenFD, nil, nil)
        guard fd >= 0 else { return }
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == 0 || uid == allowUID else {
            close(fd)
            return
        }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let client = Client(fd: fd)
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.read(from: client) }
        client.source = src
        clients[fd] = client
        src.resume()
        send(HelperHello(version: HelperConstants.helperVersion, protocolVersion: HelperConstants.protocolVersion,
                         source: power.mode.rawValue), to: client)
        reconfigure()
    }

    private func read(from client: Client) {
        var chunk = [UInt8](repeating: 0, count: 4096)
        let n = recv(client.fd, &chunk, chunk.count, 0)
        if n <= 0 {
            if n == 0 || (errno != EAGAIN && errno != EWOULDBLOCK) { drop(client) }
            return
        }
        client.buffer.append(contentsOf: chunk[0..<n])
        while let newline = client.buffer.firstIndex(of: 0x0A) {
            let line = client.buffer[client.buffer.startIndex..<newline]
            client.buffer.removeSubrange(client.buffer.startIndex...newline)
            if let request = try? JSONDecoder().decode(HelperRequest.self, from: Data(line)) {
                client.interval = request.interval
                client.wantsProcesses = request.processes ?? false
                reconfigure()
            }
        }
        if client.buffer.count > 65536 { drop(client) }
    }

    private func drop(_ client: Client) {
        guard !client.closed else { return }
        client.closed = true
        client.source?.cancel()
        client.writeSource?.cancel()
        client.writeSource = nil
        clients.removeValue(forKey: client.fd)
        close(client.fd)
        reconfigure()
    }

    /// Runs the sampler at the fastest interval any client asked for; stops it when nobody listens.
    private func reconfigure() {
        if clients.isEmpty {
            power.stop()
        } else {
            let interval = clients.values.map(\.interval).min() ?? 1.0
            power.start(interval: interval)
        }
        let processClients = clients.values.filter(\.wantsProcesses)
        if processClients.isEmpty {
            processTimer?.cancel()
            processTimer = nil
            processInterval = 0
        } else {
            let interval = max(1.0, processClients.map(\.interval).min() ?? 1.0)
            if processTimer == nil || abs(interval - processInterval) > 0.001 {
                processTimer?.cancel()
                processInterval = interval
                _ = processSampler.sample() // prime CPU-time baseline
                let t = DispatchSource.makeTimerSource(queue: queue)
                t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(50))
                t.setEventHandler { [weak self] in self?.broadcastProcesses() }
                processTimer = t
                t.resume()
            }
        }
    }

    private func broadcastProcesses() {
        let list = HelperProcessList(timestamp: Date().timeIntervalSince1970, items: processSampler.sample())
        for client in clients.values where client.wantsProcesses { send(list, to: client) }
    }

    private func broadcast(_ sample: HelperPowerSample) {
        for client in clients.values { send(sample, to: client) }
    }

    private func send<T: Encodable>(_ message: T, to client: Client) {
        guard !client.closed, var data = try? encoder.encode(message) else { return }
        data.append(0x0A)
        client.outbox.append(data)
        if client.outbox.count > maxOutbox {
            drop(client)
            return
        }
        flush(client)
    }

    /// Writes as much of the outbox as the socket accepts; the rest is sent when the socket becomes writable.
    private func flush(_ client: Client) {
        while !client.outbox.isEmpty && !client.closed {
            let written = client.outbox.withUnsafeBytes { Darwin.send(client.fd, $0.baseAddress, $0.count, 0) }
            if written > 0 {
                client.outbox.removeFirst(written)
            } else if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                break
            } else {
                drop(client)
                return
            }
        }
        if client.outbox.isEmpty {
            client.writeSource?.cancel()
            client.writeSource = nil
        } else if client.writeSource == nil {
            let source = DispatchSource.makeWriteSource(fileDescriptor: client.fd, queue: queue)
            source.setEventHandler { [weak self] in self?.flush(client) }
            client.writeSource = source
            source.resume()
        }
    }
}
