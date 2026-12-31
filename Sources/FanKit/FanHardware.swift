import Foundation
#if canImport(CFanHardware)
import CFanHardware
#endif

public struct FanReading: Identifiable, Equatable, Sendable {
    public let id: Int
    public let rpm: Double
    public let minimum: Double
    public let maximum: Double
    public let target: Double
    /// True while some app, not macOS, decides this fan's speed.
    public let manual: Bool

    public init(id: Int, rpm: Double, minimum: Double, maximum: Double, target: Double, manual: Bool) {
        self.id = id; self.rpm = rpm; self.minimum = minimum
        self.maximum = maximum; self.target = target; self.manual = manual
    }

    /// Without a believable range there is no safe speed to set.
    public var controllable: Bool { minimum >= 0 && maximum > minimum && maximum < 20_000 }
}

public protocol FanHardware: AnyObject {
    func fans() -> [FanReading]
    func temperature(_ key: String) -> Double?
    func hold(_ fan: FanReading, rpm: Double) -> Bool
    func release(_ fan: Int) -> Bool
}

/// Each user keeps it on one queue or thread.
public final class MacFanHardware: FanHardware, @unchecked Sendable {
    private let smc: mb_smc_t

    public init?() {
        smc = mb_smc_open()
        if smc == 0 { return nil }
    }
    deinit { mb_smc_close(smc) }

    private func read(_ key: String) -> Double? {
        var value = 0.0
        return mb_smc_read(smc, key, &value) ? value : nil
    }

    /// The key that says who decides a fan's speed. macOS 27.3.1 answers to "F0md" where earlier versions used "F0Md".
    private func modeKey(_ fan: Int) -> String? { ["F\(fan)Md", "F\(fan)md"].first { read($0) != nil } }

    public func fans() -> [FanReading] {
        guard let count = read("FNum"), count > 0 else { return [] }
        return (0..<min(10, Int(count))).compactMap { id in
            guard let rpm = read("F\(id)Ac"), let low = read("F\(id)Mn"), let high = read("F\(id)Mx") else { return nil }
            return FanReading(id: id, rpm: max(0, rpm), minimum: low, maximum: high,
                              target: read("F\(id)Tg") ?? 0, manual: modeKey(id).flatMap(read) == 1)
        }
    }

    /// Unused sensors report 0 or nonsense, so anything outside 10 to 130 °C counts as missing.
    public func temperature(_ key: String) -> Double? {
        read(key).flatMap { (10...130).contains($0) ? $0 : nil }
    }

    public func hold(_ fan: FanReading, rpm: Double) -> Bool {
        guard fan.controllable else { return false }
        let speed = min(fan.maximum, max(fan.minimum, rpm))
        if fan.manual && abs(fan.target - speed) < 1 { return true }
        guard let mode = modeKey(fan.id) else { return false }
        return mb_smc_write(smc, mode, 1) && mb_smc_write(smc, "F\(fan.id)Tg", speed)
    }

    public func release(_ fan: Int) -> Bool { modeKey(fan).map { mb_smc_write(smc, $0, 0) } ?? false }
}
