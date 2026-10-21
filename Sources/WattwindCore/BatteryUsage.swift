import Foundation

public struct BatteryUsageFrame {
    public let timestamp: Int64
    public let percent: Int
    public let onBattery: Bool
    public var energy: [String: Double]
}

public struct BatteryUsageEstimate {
    public var pointsByKey: [String: Double] = [:]
    public var observedDrop: Double = 0
    public var unattributedDrop: Double = 0
    public var hasDischargeIntervals = false
    public init() {}

    public static func calculate(_ frames: [BatteryUsageFrame], since: Int64) -> Self {
        var result = Self()
        var previous: BatteryUsageFrame?
        var pending: [String: Double] = [:]
        for frame in frames.sorted(by: { $0.timestamp < $1.timestamp }) {
            defer { previous = frame }
            guard frame.timestamp >= since, let last = previous,
                  last.onBattery, frame.onBattery else {
                pending.removeAll()
                continue
            }
            let drop = Double(last.percent - frame.percent)
            let gap = frame.timestamp - last.timestamp
            guard gap > 0, gap <= 300 else {
                if drop > 0 {
                    result.observedDrop += drop
                    result.unattributedDrop += drop
                }
                pending.removeAll()
                continue
            }
            result.hasDischargeIntervals = true
            if drop < 0 {
                pending.removeAll()
                continue
            }
            for (key, energy) in frame.energy where energy.isFinite && energy > 0 {
                pending[key, default: 0] += energy
            }
            guard drop > 0 else { continue }
            result.observedDrop += drop
            let total = pending.values.reduce(0, +)
            if total > 0 {
                for (key, energy) in pending {
                    result.pointsByKey[key, default: 0] += drop * energy / total
                }
            } else {
                result.unattributedDrop += drop
            }
            pending.removeAll()
        }
        return result
    }
}

