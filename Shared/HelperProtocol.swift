import Foundation

/// Constants shared by the app and the privileged helper.
public enum HelperConstants {
    public static let label = "app.corescope.helper"
    public static let socketPath = "/var/run/app.corescope.helper.sock"
    public static let installedBinaryPath = "/Library/PrivilegedHelperTools/app.corescope.helper"
    public static let launchDaemonPlistPath = "/Library/LaunchDaemons/app.corescope.helper.plist"
    /// Bump whenever the helper's behaviour or wire format changes so the app offers an update.
    public static let helperVersion = "1.0.0"
    public static let protocolVersion = 1
}

/// First line sent by the helper after a client connects.
public struct HelperHello: Codable, Sendable {
    public var type = "hello"
    public var version: String
    public var protocolVersion: Int
    /// "ioreport" (Energy Model counters read as root) or "powermetrics".
    public var source: String

    public init(version: String, protocolVersion: Int, source: String) {
        self.version = version
        self.protocolVersion = protocolVersion
        self.source = source
    }
}

/// Power sample streamed by the helper. All values are average watts over `elapsed` seconds.
public struct HelperPowerSample: Codable, Sendable {
    public var type = "sample"
    public var timestamp: Double
    public var elapsed: Double
    public var source: String
    public var cpu: Double?
    public var gpu: Double?
    public var ane: Double?
    public var dram: Double?
    /// CPU + GPU + ANE (what powermetrics calls "Combined Power").
    public var package: Double?
    /// Every non-detail Energy Model channel converted to watts (ioreport source only).
    public var components: [String: Double]
    /// Set by the app (never sent by the helper) when CPU, cluster, ANE and DRAM figures come from Energy Model
    /// channels read in step with a powermetrics sample.
    public var energyModel: Bool?

    public init(timestamp: Double, elapsed: Double, source: String, cpu: Double?, gpu: Double?, ane: Double?,
                dram: Double?, package: Double?, components: [String: Double]) {
        self.timestamp = timestamp
        self.elapsed = elapsed
        self.source = source
        self.cpu = cpu
        self.gpu = gpu
        self.ane = ane
        self.dram = dram
        self.package = package
        self.components = components
    }
}

/// Message from the app to the helper (one JSON object per line).
public struct HelperRequest: Codable, Sendable {
    /// Desired sampling interval in seconds.
    public var interval: Double
    /// Whether the client wants the full process list (all users, including root processes).
    public var processes: Bool?
    public init(interval: Double, processes: Bool) {
        self.interval = interval
        self.processes = processes
    }
}

public struct HelperProcessInfo: Codable, Sendable {
    public var pid: Int32
    public var name: String
    public var user: String
    /// Percent of one CPU core over the last interval (can exceed 100 for multi-threaded processes).
    public var cpu: Double
    /// Physical footprint in bytes (the "Memory" column of Activity Monitor).
    public var memory: UInt64
    public var threads: Int32

    public init(pid: Int32, name: String, user: String, cpu: Double, memory: UInt64, threads: Int32) {
        self.pid = pid
        self.name = name
        self.user = user
        self.cpu = cpu
        self.memory = memory
        self.threads = threads
    }
}

public struct HelperProcessList: Codable, Sendable {
    public var type = "processes"
    public var timestamp: Double
    public var items: [HelperProcessInfo]
    public init(timestamp: Double, items: [HelperProcessInfo]) {
        self.timestamp = timestamp
        self.items = items
    }
}

public struct HelperEnvelope: Codable, Sendable {
    public var type: String
}
