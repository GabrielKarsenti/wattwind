import Foundation

public enum FanMode: Codable, Equatable, Sendable {
    case automatic
    case fullSpeed
    case fixed(rpm: Double)
    /// Slowest at `start`, fastest at `full`, both in °C.
    case temperature(sensor: String, start: Double, full: Double)
}

public enum FanPolicy {
    /// The speed to hold, or nil to let macOS decide. Anything unclear goes to macOS.
    public static func speed(_ mode: FanMode, fan: FanReading, celsius: (String) -> Double?) -> Double? {
        guard fan.controllable else { return nil }
        switch mode {
        case .automatic: return nil
        case .fullSpeed: return fan.maximum
        case .fixed(let rpm):
            return rpm.isFinite ? min(fan.maximum, max(fan.minimum, rpm)) : nil
        case .temperature(let sensor, let start, let full):
            guard start.isFinite, full.isFinite, full > start,
                  let now = celsius(sensor), now.isFinite else { return nil }
            let share = min(1, max(0, (now - start) / (full - start)))
            return fan.minimum + share * (fan.maximum - fan.minimum)
        }
    }

    /// Speeds up at once but slows down gently, so the fans don't hunt up and down.
    public static func eased(from last: Double?, to next: Double, step: Double = 250) -> Double {
        guard let last, next < last else { return next }
        return max(next, last - step)
    }
}

/// Overrides every setting when the processor is too hot, until it has clearly cooled.
public struct HeatGuard: Sendable {
    public static let limit = 95.0
    public static let cooled = 85.0
    public private(set) var active = false
    public init() {}
    public mutating func update(cpu: Double?) -> Bool {
        if let cpu { if cpu >= Self.limit { active = true } else if cpu <= Self.cooled { active = false } }
        return active
    }
}
