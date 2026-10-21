import Foundation
import CoreGraphics
import AppKit
import Darwin

public enum DisplayPowerReader {
    public static var isVividRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.goodsnooze.vivid")
            .contains { !$0.isTerminated }
    }

    typealias GetBrightness = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let getter: GetBrightness? = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }
        .map { unsafeBitCast($0, to: GetBrightness.self) }

    /// A brightness *level* estimate, not photometric luminance. The native
    /// slider is the 0–100 baseline; the transfer-table white gain extends it.
    /// Read the table rather than treating a running boost app as enabled.
    public static func extendedLevel(basePercent: Double?, displayID: UInt32) -> Double? {
        guard let basePercent else { return nil }
        let capacity = CGDisplayGammaTableCapacity(displayID)
        guard capacity > 1, capacity <= 16384 else { return nil }
        var red = [CGGammaValue](repeating: 0, count: Int(capacity))
        var green = red, blue = red
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(displayID, capacity, &red, &green, &blue, &count) == .success,
              count > 1, count <= capacity else { return nil }
        let end = Int(count) - 1
        // Maximum channel avoids mistaking Night Shift's warmer white for dimming.
        let gain = Double(max(red[end], green[end], blue[end]))
        guard gain.isFinite, gain > 0, gain <= 8 else { return nil }
        return basePercent * (abs(gain - 1) < 0.02 ? 1 : gain)
    }

    public static func snapshot() -> (brightness: Double?, awake: Bool, count: Int, extendedLevel: Double?) {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return (nil, false, 0, nil) }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success,
              let builtIn = ids.prefix(Int(count)).first(where: { CGDisplayIsBuiltin($0) != 0 }) else {
            return (nil, false, Int(count), nil)
        }
        var value: Float = 0
        let brightness: Double?
        if let getter, getter(builtIn, &value) == 0, value.isFinite, (0...1).contains(value) {
            brightness = Double(value) * 100
        } else { brightness = nil }
        return (brightness, CGDisplayIsAsleep(builtIn) == 0, Int(count), extendedLevel(basePercent: brightness, displayID: builtIn))
    }
}

final class SystemCPUReader {
    private var previous: (busy: UInt64, total: UInt64)?
    func read() -> Double? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks
        let busy = UInt64(ticks.0) + UInt64(ticks.1) + UInt64(ticks.3)
        let total = busy + UInt64(ticks.2)
        let current = (busy: busy, total: total)
        defer { previous = current }
        guard let last = previous, total > last.total, busy >= last.busy else { return nil }
        return min(100, Double(busy - last.busy) / Double(total - last.total) * 100)
    }
}
