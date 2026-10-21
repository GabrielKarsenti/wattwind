import Foundation

public enum BrightnessSaverPolicy {
    /// Never raise an already dim display and never apply a cap on AC power.
    public static func target(current: Double, cap: Double, enabled: Bool, onBattery: Bool) -> Double? {
        guard enabled, onBattery, current.isFinite, cap.isFinite,
              (0...100).contains(current), (20...80).contains(cap), current > cap + 0.5 else { return nil }
        return cap
    }
    /// Restore only when the user hasn't changed brightness since our write.
    public static func shouldRestore(current: Double, applied: Double) -> Bool {
        current.isFinite && applied.isFinite && abs(current - applied) <= 1
    }
}
