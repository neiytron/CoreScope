import Foundation

// CoreScope privileged helper.
//
// macOS only refreshes the IOReport "Energy Model" counters (CPU / ANE / DRAM energy) for privileged processes,
// so this small daemon runs as root (installed as a LaunchDaemon after the user approves with an admin password)
// and streams power samples to the CoreScope app over a Unix socket owned by the installing user.

signal(SIGPIPE, SIG_IGN)

var allowUID: uid_t?
var probeMode = false
var devMode = false
var socketPath = HelperConstants.socketPath
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let arg = arguments.removeFirst()
    switch arg {
    case "--allow-uid":
        if !arguments.isEmpty, let value = UInt32(arguments.removeFirst()) { allowUID = value }
    case "--version":
        print(HelperConstants.helperVersion)
        exit(0)
    case "--probe":
        probeMode = true
    case "--dev":
        // Development only: run unprivileged (power data unavailable, own-user processes only).
        devMode = true
    case "--socket":
        if !arguments.isEmpty { socketPath = arguments.removeFirst() }
    default:
        break
    }
}

let queue = DispatchQueue(label: "app.corescope.helper")
let power = PowerService(queue: queue)

if probeMode {
    // Diagnostic: print three samples as JSON and exit.
    var count = 0
    power.onSample = { sample in
        if let data = try? JSONEncoder().encode(sample), let text = String(data: data, encoding: .utf8) { print(text) }
        count += 1
        if count >= 3 { exit(0) }
    }
    queue.async { power.start(interval: 1.0) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
        print("no samples received (energy counters and powermetrics both require root)")
        exit(3)
    }
    dispatchMain()
}

guard getuid() == 0 || devMode else {
    helperLog("CoreScopeHelper must run as root (installed by CoreScope as a LaunchDaemon).")
    exit(1)
}

let server = SocketServer(path: socketPath, allowUID: allowUID ?? (devMode ? getuid() : nil), queue: queue, power: power)
queue.async {
    if !server.start() { exit(2) }
}
dispatchMain()
