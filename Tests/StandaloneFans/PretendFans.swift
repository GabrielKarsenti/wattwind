import Foundation

/// Two fans and a processor that exist only in memory.
final class PretendFans: FanHardware {
    var rpm: [Double] = [2000, 2100], held: [Double?] = [nil, nil], cpu: Double? = 50, refuses = false
    let low = 1500.0, high = [5300.0, 5800.0]
    func fans() -> [FanReading] {
        (0..<2).map { FanReading(id: $0, rpm: held[$0] ?? rpm[$0], minimum: low, maximum: high[$0], target: held[$0] ?? 0, manual: held[$0] != nil) }
    }
    func temperature(_ key: String) -> Double? { key.hasPrefix("Tp") ? cpu : nil }
    func hold(_ fan: FanReading, rpm: Double) -> Bool { if refuses { return false }; held[fan.id] = rpm; note(); return true }
    func release(_ fan: Int) -> Bool { held[fan] = nil; note(); return true }
    /// Lets a check in another program see what the helper did.
    private func note() {
        guard let path = ProcessInfo.processInfo.environment["PRETEND_FANS_LOG"] else { return }
        try? held.map { $0.map { String(Int($0)) } ?? "auto" }.joined(separator: " ").write(toFile: path, atomically: true, encoding: .utf8)
    }
}
