import CoreGraphics
import Foundation

// The light behind the Apple logo on the lid of a MacBook Pro that has one.
//
// Swoop and Wattwind each have a copy of this file. Keep the two the same. Neither app stores the level: macOS
// does, so both always show the same one, and it holds while they are closed and after a restart.

/// What macOS goes by: rows of [from, to], which it draws a line between.
struct LogoTables: Codable, Equatable, Sendable {
    /// The screen's brightness to the logo's, in nits.
    var level: [[Double]]
    /// The light in the room, in lux, to the least and the most the logo may have.
    var least: [[Double]]
    var most: [[Double]]

    private static let end = Double(Float.greatestFiniteMagnitude)

    /// Apple's own, read from macOS 27.3: the logo follows the screen and the room.
    static let automatic = LogoTables(
        level: [[0, 0], [0.1, 12.5], [16.84, 12.5], [34.12, 28.62], [50, 45.37], [69.11, 65.52], [140, 150], [300, 300], [600, 1000], [end, 1000]],
        least: [[0, 12.5], [190, 150], [560, 300], [1350, 1000], [end, 1000]],
        most: [[0, 180], [190, 1000], [end, 1000]])

    /// One level, whatever the screen and the room do. It holds with the screen at zero too.
    ///
    /// The level isn't in the limits. macOS works those out only when the light in the room changes or the screen
    /// wakes, and goes by the old ones until then, so in a dark room the logo would stay at the level before this one.
    static func fixed(_ nits: Double) -> LogoTables {
        LogoTables(level: [[0, nits], [1000, nits], [end, nits]], least: [[0, 0], [end, 0]], most: [[0, LogoScale.most], [end, LogoScale.most]])
    }

    /// The level, if it is one level.
    var fixedNits: Double? {
        guard let nits = level.first?.last, Self.isFlat(level, nits), hasOpenLimits || Self.isFlat(least + most, nits) else { return nil }
        return nits
    }
    /// The first version wrote the level in the limits too.
    var hasOpenLimits: Bool { Self.isFlat(least, 0) && Self.isFlat(most, LogoScale.most) }

    private static func isFlat(_ rows: [[Double]], _ nits: Double) -> Bool { rows.allSatisfy { $0.count == 2 && same($0[1], nits) } }

    /// macOS keeps them as 32-bit numbers, so they come back a little different.
    func matches(_ other: LogoTables) -> Bool {
        func same(_ a: [[Double]], _ b: [[Double]]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { $0.count == $1.count && zip($0, $1).allSatisfy(Self.same) }
        }
        return same(level, other.level) && same(least, other.least) && same(most, other.most)
    }

    private static func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= max(abs(a), abs(b)) * 1e-5 + 1e-6 }
}

/// Percent on the slider to nits. Like the screen's own slider it follows the eye, so 50% looks about half as bright.
enum LogoScale {
    static let least = 12.5, most = 1000.0

    static func nits(_ percent: Int) -> Double {
        percent <= 0 ? 0 : least + (most - least) * pow(Double(min(percent, 100)) / 100, 2.2)
    }

    static func percent(_ nits: Double) -> Int {
        nits <= 0 ? 0 : min(100, max(1, Int((pow(max(0, nits - least) / (most - least), 1 / 2.2) * 100).rounded())))
    }
}

struct LogoReading: Equatable, Sendable {
    var tables: LogoTables
    /// What it is lit at, or was before macOS turned it off.
    var nits: Double
    /// False while macOS keeps it off: the lid is closed, the screen is at zero or the Mac sleeps.
    var isLit: Bool
}

protocol LogoLighting: Sendable {
    /// Nil on a Mac without a lit logo, or if macOS doesn't tell.
    func read() -> LogoReading?
    /// True once macOS has the new ones.
    func write(_ tables: LogoTables) -> Bool
    /// macOS turns the logo off when it sees the lid close. This tells its light control otherwise.
    func say(lidClosed: Bool)
}

/// Does nothing; reads as a Mac without a lit logo.
struct NoLogoLight: LogoLighting {
    func read() -> LogoReading? { nil }
    func write(_ tables: LogoTables) -> Bool { false }
    func say(lidClosed: Bool) {}
}

@objc private protocol BrightnessSystemBridge: NSObjectProtocol {
    @objc(setProperty:forKey:) func set(_ value: Any, forKey key: String) -> Bool
}

/// Private CoreBrightness.framework, tried on macOS 27.3. Everything is looked up by name, so a macOS without it
/// reads as a Mac without a lit logo.
final class LogoLight: LogoLighting, @unchecked Sendable {
    private enum Key {
        static let state = "LEPWMState", lid = "ClamshellUpdate"
        static let level = "LEPWMBrightnessNitsMapping"
        static let least = "LEPWMLuxToMinNitsRestrictionMapping", most = "LEPWMLuxToMaxNitsRestrictionMapping"
    }
    private static let read = NSSelectorFromString("copyPropertyForKey:")
    private let lock = NSLock()
    private lazy var client: NSObject? = {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) != nil,
              let found = NSClassFromString("BrightnessSystemClient") as? NSObject.Type else { return nil }
        let made = found.init()
        return made.responds(to: Self.read) && made.responds(to: NSSelectorFromString("setProperty:forKey:")) ? made : nil
    }()

    func read() -> LogoReading? { lock.withLock { reading() } }

    func write(_ tables: LogoTables) -> Bool {
        lock.withLock {
            guard reading() != nil else { return false }
            set(tables.level, Key.level)
            set(tables.least, Key.least)
            set(tables.most, Key.most)
            Self.apply()
            // macOS says yes to anything, so look.
            return reading()?.tables.matches(tables) == true
        }
    }

    func say(lidClosed: Bool) { lock.withLock { set(lidClosed, Key.lid) } }

    private func reading() -> LogoReading? {
        guard let state = get(Key.state) as? [String: Any], let nits = state["AppliedNits"] as? NSNumber, let factor = state["Factor"] as? NSNumber,
              let level = get(Key.level) as? [[NSNumber]], let least = get(Key.least) as? [[NSNumber]], let most = get(Key.most) as? [[NSNumber]]
        else { return nil }
        func rows(_ table: [[NSNumber]]) -> [[Double]] { table.map { $0.map(\.doubleValue) } }
        return LogoReading(tables: LogoTables(level: rows(level), least: rows(least), most: rows(most)), nits: nits.doubleValue, isLit: factor.doubleValue > 0.5)
    }

    // A copy is the caller's to let go, which Swift can't see from the name.
    private func get(_ key: String) -> Any? { client?.perform(Self.read, with: key)?.takeRetainedValue() }

    private func set(_ value: Any, _ key: String) {
        guard let client else { return }
        _ = unsafeBitCast(client, to: (any BrightnessSystemBridge).self).set(value, forKey: key)
    }

    /// macOS looks at the tables the next time the screen's brightness is set, so set it to what it is.
    private static func apply() {
        typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
        typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
        guard let services = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
              let get = dlsym(services, "DisplayServicesGetBrightness"), let set = dlsym(services, "DisplayServicesSetBrightness") else { return }
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success,
              let screen = ids.prefix(Int(count)).first(where: { CGDisplayIsBuiltin($0) != 0 }) else { return }
        var now: Float = 0
        guard unsafeBitCast(get, to: Get.self)(screen, &now) == 0 else { return }
        _ = unsafeBitCast(set, to: Set.self)(screen, now)
    }
}

/// The level for a slider. It asks macOS each time, so a change in the other app shows here too.
@MainActor
final class LogoControl: ObservableObject {
    /// Nil on a Mac without a lit logo.
    @Published private(set) var percent: Int?
    @Published private(set) var isAutomatic = true
    @Published private(set) var problem: String?
    /// What it is really at, while macOS holds it back. Right after it stopped following the screen macOS still goes
    /// by its last limits for the room, until the light there changes or the screen wakes.
    @Published private(set) var heldBackAt: Int?
    private var behind = 0
    private let light: any LogoLighting
    /// One at a time and away from the main thread, because each call waits for macOS.
    private let queue = DispatchQueue(label: "logo-light", qos: .userInitiated)
    private var changes = 0

    init(_ light: any LogoLighting = LogoLight()) {
        self.light = light
        // Whether there is one decides whether anything is shown that could ask.
        Task { await refresh() }
    }

    func refresh() async {
        let before = changes
        let now = await ask { light in
            let now = light.read()
            guard let tables = now?.tables, let nits = tables.fixedNits, !tables.hasOpenLimits else { return now }
            _ = light.write(.fixed(nits))
            return light.read()
        }
        // An answer from before a change is old.
        guard before == changes else { return }
        show(now)
        let actual = now.flatMap { now in now.tables.fixedNits.flatMap { now.isLit && abs(LogoScale.percent($0) - LogoScale.percent(now.nits)) > 1 ? LogoScale.percent(now.nits) : nil } }
        // It takes a moment to get to a new level.
        behind = actual == nil ? 0 : behind + 1
        if behind != 1, heldBackAt != actual { heldBackAt = actual }
    }

    func set(_ percent: Int) async { await write(.fixed(LogoScale.nits(percent))) }
    func followScreen() async { await write(.automatic) }

    private func write(_ tables: LogoTables) async {
        changes += 1
        let change = changes
        (behind, heldBackAt) = (0, nil)
        isAutomatic = tables.fixedNits == nil
        if let nits = tables.fixedNits { percent = LogoScale.percent(nits) }
        let (kept, now) = await ask { light in (light.write(tables), light.read()) }
        guard change == changes else { return }
        show(now)
        problem = kept ? nil : "macOS didn’t accept that."
    }

    private func show(_ now: LogoReading?) {
        let fixed = now?.tables.fixedNits
        let new = now.map { LogoScale.percent(fixed ?? $0.nits) }
        if percent != new { percent = new }
        if isAutomatic != (fixed == nil) { isAutomatic = fixed == nil }
    }

    private func ask<Answer: Sendable>(_ question: @escaping @Sendable (any LogoLighting) -> Answer) async -> Answer {
        await withCheckedContinuation { done in queue.async { [light] in done.resume(returning: question(light)) } }
    }
}
