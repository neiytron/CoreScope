import Foundation
import Observation

/// Main-thread model observed by every view. Receives snapshots from the sampler.
@Observable
final class MonitorStore {
    var snapshot = Snapshot.empty
    var info: StaticSystemInfo
    var tick = 0
    var helperState: HelperClient.State = .notInstalled
    var sensorStats: [String: SensorStat] = [:]
    /// Number of on-screen views that need the process list (the helper only sends it when asked).
    var processConsumers = 0 { didSet { onProcessDemandChange?(processConsumers > 0) } }
    /// Number of on-screen views that show every sensor (switches the sampler to full-rate sensor reads).
    var detailConsumers = 0 { didSet { onDetailDemandChange?(detailConsumers > 0) } }

    @ObservationIgnored let history: HistoryStore
    @ObservationIgnored var onProcessDemandChange: ((Bool) -> Void)?
    @ObservationIgnored var onDetailDemandChange: ((Bool) -> Void)?
    /// Active seconds spent in each DVFS operating point since launch or the last reset,
    /// keyed by cluster id ("P0", "E0" …) or "gpu". Same order as the domain's frequency table.
    @ObservationIgnored private(set) var residency: [String: [Double]] = [:]

    init(info: StaticSystemInfo) {
        self.info = info
        history = HistoryStore(capacity: 7200)
    }

    private func accumulate(_ id: String, _ reading: FrequencyReading?, interval: Double) {
        guard let reading, !reading.stateFractions.isEmpty, interval > 0 else { return }
        var totals = residency[id] ?? []
        if totals.count != reading.stateFractions.count { totals = Array(repeating: 0, count: reading.stateFractions.count) }
        let active = reading.activeResidency * interval
        for i in totals.indices { totals[i] += reading.stateFractions[i] * active }
        residency[id] = totals
    }

    func apply(_ s: Snapshot) {
        history.append(time: s.timestamp.timeIntervalSince1970, metrics: s.metrics)
        for cluster in s.cpu.clusters { accumulate(cluster.id, cluster.frequency, interval: s.interval) }
        accumulate("gpu", s.gpu.frequency, interval: s.interval)
        // Min / max / average of every metric since launch (or the last reset), keyed by metric key.
        var stats = sensorStats
        for (key, value) in s.metrics where value.isFinite {
            if stats[key] == nil {
                stats[key] = SensorStat(value)
            } else {
                stats[key]!.add(value)
            }
        }
        sensorStats = stats
        snapshot = s
        tick += 1
    }

    func resetStats() {
        sensorStats.removeAll()
        residency.removeAll()
    }

    func sensor(_ id: String) -> SensorReading? { snapshot.sensors.first { $0.id == id } }

    var helperConnected: Bool { helperState.isConnected }
}
