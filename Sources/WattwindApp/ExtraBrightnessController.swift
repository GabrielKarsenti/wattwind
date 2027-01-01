import Foundation
import WattwindCore

struct BoostScreen: Identifiable {
    let id: UInt32
    /// Stays the same when the display is unplugged and comes back.
    let key: String
    let builtIn: Bool
    /// The one with the window being used.
    var inUse = true
    /// How far past white the display can go at all. 1 is a display without HDR.
    var potential: Double
    /// Awake, and not under a closed lid.
    var lit = true
    /// What macOS's own slider is at.
    var base: Double?
}

@MainActor protocol BoostScreens: AnyObject {
    func list() -> [BoostScreen]
    /// How far past white macOS lets it go right now.
    func headroom(_ id: UInt32) -> Double
    func table(_ id: UInt32) -> LightTable?
    func write(_ table: LightTable, to id: UInt32) -> Bool
    /// Shows macOS something HDR, which is what makes it raise the display.
    func light(_ id: UInt32, _ on: Bool)
    func setBase(_ percent: Double, for id: UInt32)
    /// The same right after a key, while macOS is still on its way and doesn't listen to `setBase`.
    func putBack(_ percent: Double, for id: UInt32)
    var vividIsOpen: Bool { get }
    var isHot: Bool { get }
}

/// Brightness past 100%, and below the lowest macOS has.
@MainActor
final class ExtraBrightnessController: ObservableObject {
    enum Screens: String, CaseIterable, Identifiable {
        case all, builtIn, external, inUse
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "Every display"
            case .builtIn: "Only the MacBook's"
            case .external: "Only external ones"
            case .inUse: "The one I'm using"
            }
        }
    }
    enum AtLaunch: String, CaseIterable, Identifiable {
        case same, on, off
        var id: String { rawValue }
        var title: String { switch self { case .same: "As it was"; case .on: "On"; case .off: "Off" } }
    }

    @Published private(set) var isOn: Bool
    /// Darker than macOS goes. It never starts by itself, so nobody is met by a black screen.
    @Published private(set) var isDark = false
    @Published var darkness: Double { didSet { keep(darkness, "darkness", oldValue) } }
    @Published var which: Screens { didSet { keep(which.rawValue, "which", oldValue.rawValue) } }
    @Published var atLaunch: AtLaunch { didSet { keep(atLaunch.rawValue, "atLaunch", oldValue.rawValue) } }
    /// Off by itself after this many minutes. 0 is never.
    @Published var minutes: Int { didSet { keep(minutes, "minutes", oldValue); startClock() } }
    /// It waits while the battery is at or below this. 0 is never.
    @Published var batteryLimit: Int { didSet { keep(batteryLimit, "batteryLimit", oldValue) } }
    @Published var usesKeys: Bool { didSet { keep(usesKeys, "keys", oldValue) } }
    @Published var showsLevel: Bool { didSet { keep(showsLevel, "showsLevel", oldValue) } }
    @Published var keepsTogether: Bool { didSet { keep(keepsTogether, "together", oldValue) } }
    @Published private(set) var levels: [String: Double]
    @Published private(set) var excluded: Set<String>
    /// What each display's colors are multiplied by now.
    @Published private(set) var gains: [UInt32: Double] = [:]
    /// Why it isn't as bright as asked.
    @Published private(set) var note: String?
    /// The level to show for a moment, after a key.
    var onStep: ((Double) -> Void)?
    /// Which of the keys it wants for itself may have changed.
    var onChange: (() -> Void)?

    private struct State {
        var plain: LightTable
        var sent: LightTable?
        var gain = 1.0
        var since: Date
        /// When somebody else's table was built on, to notice a tug of war.
        var adopted: [Date] = []
    }
    private let screens: BoostScreens
    private let defaults: UserDefaults
    private let now: () -> Date
    private var states: [UInt32: State] = [:]
    /// Displays left alone until it is turned on again, and why.
    private var refused: [UInt32: String] = [:]
    private var before: [UInt32: Double] = [:]
    /// macOS answers the key for darker as well. What its own slider was at, to put back until then.
    private var held: [UInt32: (base: Double, until: Date)] = [:]
    /// What macOS's slider says, and what it said before it last moved.
    private var seen: [UInt32: Double] = [:]
    private var moved: [UInt32: (from: Double, at: Date)] = [:]
    private var battery: (onBattery: Bool, percent: Int)?
    private var saverDims = false
    private var endsAt: Date?
    private var timer: Timer?
    private var stopped = false

    init(screens: BoostScreens, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.screens = screens
        self.defaults = defaults
        self.now = now
        func stored<T>(_ key: String, _ normal: T) -> T { defaults.object(forKey: "extraBrightness." + key) as? T ?? normal }
        let atLaunch = AtLaunch(rawValue: stored("atLaunch", "")) ?? .same
        self.atLaunch = atLaunch
        isOn = atLaunch == .same ? stored("on", false) : atLaunch == .on
        darkness = min(90, max(10, stored("darkness", 50.0)))
        which = Screens(rawValue: stored("which", "")) ?? .all
        minutes = max(0, stored("minutes", 0))
        batteryLimit = min(100, max(0, stored("batteryLimit", 20)))
        usesKeys = stored("keys", true)
        showsLevel = stored("showsLevel", true)
        keepsTogether = stored("together", false)
        levels = stored("levels", [String: Double]()).filter { $0.value.isFinite && (100...ExtraBrightness.top).contains($0.value) }
        excluded = Set(stored("excluded", [String]()))
        startClock()
    }

    private func keep<T: Equatable>(_ value: T, _ key: String, _ old: T) {
        guard value != old else { return }
        defaults.set(value, forKey: "extraBrightness." + key)
        update()
    }

    // MARK: Asking for it

    func turn(on: Bool) {
        guard on != isOn else { return }
        if on {
            refused = [:]
            isDark = false
            for screen in screens.list() where canBoost(screen) && chosen(screen) {
                if level(screen.key) < 101 { levels[screen.key] = remembered(screen.key) }
                // Extra brightness on a screen that is turned down would just be a screen that is turned up.
                if let base = screen.base, base < 99.5 { before[screen.id] = base; screens.setBase(100, for: screen.id) }
            }
            saveLevels()
        } else {
            for (key, level) in levels where level > 101 { defaults.set(level, forKey: "extraBrightness.last." + key) }
            for screen in screens.list() {
                if let old = before[screen.id], let base = screen.base, base > 99 { screens.setBase(old, for: screen.id) }
            }
            before = [:]
        }
        set(isOn: on)
        update()
    }

    /// The shortcut. At 100% it has something to add, also when the sliders go past that already.
    func toggle() {
        if isOn, !screens.list().contains(where: { canBoost($0) && chosen($0) && level($0.key) > 100 }) { set(isOn: false) }
        turn(on: !isOn)
    }

    func turn(dark: Bool) {
        guard dark != isDark else { return }
        if dark { refused = [:] }
        isDark = dark
        update()
    }

    /// From a slider that goes from 0 to 200.
    func set(_ percent: Double, for id: UInt32) {
        guard let screen = screens.list().first(where: { $0.id == id }) else { return }
        let percent = ExtraBrightness.snapped(percent)
        for one in keepsTogether ? screens.list() : [screen] {
            screens.setBase(ExtraBrightness.split(percent).base, for: one.id)
            if canBoost(one) { levels[one.key] = max(100, min(ExtraBrightness.top, percent)) }
            before[one.id] = nil
        }
        saveLevels()
        update()
    }

    func use(_ key: String, _ on: Bool) {
        if on { excluded.remove(key) } else { excluded.insert(key) }
        defaults.set(excluded.sorted(), forKey: "extraBrightness.excluded")
        update()
    }

    /// A brightness key, while it is this app's. See `wantsUp` and `wantsDown`.
    func step(up: Bool, fine: Bool) {
        guard let screen = keyScreen else { return }
        if !up, let base = screen.base {
            // The key can be here before the news that macOS has moved already.
            var was = max(base, seen[screen.id] ?? base)
            if let moved = moved[screen.id], now().timeIntervalSince(moved.at) < 0.3 { was = max(was, moved.from) }
            if let held = held[screen.id], now() < held.until { was = max(was, held.base) }
            held[screen.id] = (was, now().addingTimeInterval(0.6))
            if base < was - 0.5 { screens.putBack(was, for: screen.id) }
        }
        let next = ExtraBrightness.stepped(isOn ? level(screen.key) : 100, up: up, fine: fine)
        if up && !isOn {
            // The key is about this display. What another one was at before stays remembered.
            for key in levels.keys { levels[key] = 100 }
            refused = [:]
            set(isOn: true)
        }
        for one in keepsTogether ? screens.list().filter(canBoost) : [screen] { levels[one.key] = next }
        saveLevels()
        update()
        if showsLevel { onStep?(next) }
    }

    /// At 100% macOS has nothing left to do with the key that makes it brighter.
    var wantsUp: Bool {
        guard usesKeys, !isDark, let screen = keyScreen, let base = screen.base else { return false }
        return base >= 99.5
    }
    /// On the way down the extra goes first.
    var wantsDown: Bool {
        guard usesKeys, isOn, !isDark, let screen = keyScreen else { return false }
        return level(screen.key) > 100
    }
    /// The keys belong to the MacBook's own display, as they do in macOS.
    private var keyScreen: BoostScreen? {
        screens.list().first { $0.builtIn && canBoost($0) && chosen($0) && reason($0) == nil && $0.lit && ($0.base ?? 0) >= ExtraBrightness.dimmest }
    }

    // MARK: What a display can do

    var all: [BoostScreen] { screens.list() }
    func canBoost(_ screen: BoostScreen) -> Bool { screen.potential > 1.05 }
    func canBoost(_ id: UInt32) -> Bool { screens.list().first { $0.id == id }.map(canBoost) ?? false }
    func level(_ key: String) -> Double { levels[key] ?? 100 }
    /// For the slider: what was asked for, so it doesn't move by itself while macOS catches up.
    func shown(_ id: UInt32, base: Double) -> Double {
        guard isOn, !isDark, let screen = screens.list().first(where: { $0.id == id }), canBoost(screen), chosen(screen) else { return base }
        return base * level(screen.key) / 100
    }
    private func remembered(_ key: String) -> Double { max(101, defaults.object(forKey: "extraBrightness.last." + key) as? Double ?? 150) }
    private func chosen(_ screen: BoostScreen) -> Bool {
        guard !excluded.contains(screen.key) else { return false }
        switch which {
        case .all: return true
        case .builtIn: return screen.builtIn
        case .external: return !screen.builtIn
        case .inUse: return screen.inUse
        }
    }

    private func reason(_ screen: BoostScreen) -> String? {
        if screens.vividIsOpen { return "Vivid is open, so Wattwind leaves the extra brightness to it." }
        if screens.isHot { return "Waiting for your Mac to cool down." }
        if let battery, battery.onBattery {
            if saverDims { return "Waiting while \u{201C}Dim the display on battery\u{201D} is on." }
            if batteryLimit > 0, battery.percent <= batteryLimit { return "Waiting for the battery to be above \(batteryLimit)%." }
        }
        return nil
    }

    // MARK: Doing it

    func power(onBattery: Bool, percent: Int, saverDims: Bool) {
        battery = (onBattery, percent)
        self.saverDims = saverDims
        update()
    }

    /// Somebody moved macOS's own slider.
    func baseChanged(_ id: UInt32, to percent: Double) {
        if let held = held[id], now() < held.until, percent < held.base - 0.5 { screens.putBack(held.base, for: id); return }
        if let old = seen[id], old != percent {
            // It gets there in several small moves.
            let isSame = moved[id].map { now().timeIntervalSince($0.at) < 0.3 } ?? false
            moved[id] = (isSame ? moved[id]!.from : old, now())
        }
        seen[id] = percent
        let all = screens.list()
        if keepsTogether, all.first(where: { $0.id == id })?.lit == true {
            for other in all where other.id != id && other.lit {
                if let base = other.base, abs(base - percent) > 1 { screens.setBase(percent, for: other.id) }
            }
        }
        update()
    }

    /// Puts every display back and stays off, for when the app quits.
    func stop() {
        stopped = true
        timer?.invalidate(); timer = nil
        for id in Array(states.keys) { release(id) }
    }

    func update() {
        guard !stopped else { return }
        if let endsAt, now() >= endsAt { self.endsAt = nil; turn(on: false); return }
        let all = screens.list()
        for id in states.keys where !all.contains(where: { $0.id == id }) { screens.light(id, false); states[id] = nil }
        for id in refused.keys where !all.contains(where: { $0.id == id }) { refused[id] = nil }
        var words: [String] = [], next: [UInt32: Double] = [:], settling = false
        for screen in all {
            if seen[screen.id] == nil { seen[screen.id] = screen.base }
            var wanted = 1.0
            if isDark, chosen(screen), !screens.vividIsOpen { wanted = darkness / 100 }
            else if isOn, !isDark, chosen(screen), canBoost(screen), level(screen.key) > 100 {
                if let reason = reason(screen) { words.append(reason) }
                else if screen.lit, (screen.base ?? 100) >= ExtraBrightness.dimmest { wanted = level(screen.key) / 100 }
            }
            let gain = settle(screen, refused[screen.id] == nil ? wanted : 1)
            next[screen.id] = gain
            if let word = refused[screen.id] { if wanted != 1 { words.append(word) }; continue }
            guard wanted > 1 else { continue }
            let waited = states[screen.id].map { now().timeIntervalSince($0.since) } ?? 0
            if gain < wanted - 0.01 {
                if waited < 5 { settling = true }
                else if gain < 1.02 { words.append("macOS isn't giving this display any extra brightness right now.") }
                else { words.append("At \(Int((gain * (screen.base ?? 100)).rounded()))% now. That is as far as macOS lets it go at the moment.") }
            }
        }
        if gains != next { gains = next }
        let word = words.first
        if note != word { note = word }
        onChange?()
        schedule(settling ? 0.1 : 2)
    }

    private func settle(_ screen: BoostScreen, _ wanted: Double) -> Double {
        let id = screen.id
        guard abs(wanted - 1) > 0.004 else { release(id); return 1 }
        var state: State
        if let known = states[id] { state = known } else {
            guard let table = screens.table(id) else { return refuse(id, "This display's colors can't be read.") }
            guard table.isPlain else { return refuse(id, "Another app is changing this display's colors, so Wattwind leaves it alone.") }
            state = State(plain: table, since: now())
        }
        var again = false
        if let sent = state.sent, let found = screens.table(id), !found.matches(sent) {
            if !found.matches(state.plain) {
                // Night colors from another app, say. Those stay, under the extra brightness.
                state.adopted = state.adopted.filter { now().timeIntervalSince($0) < 30 } + [now()]
                guard found.isPlain, state.adopted.count < 4 else {
                    screens.light(id, false); states[id] = nil
                    return refuse(id, "Another app is changing this display's colors, so Wattwind leaves it alone.")
                }
                state.plain = found
            }
            again = true
        }
        screens.light(id, wanted > 1)
        let gain = wanted > 1 ? ExtraBrightness.gain(wanted: wanted, headroom: screens.headroom(id)) : wanted
        if again || abs(gain - state.gain) > 0.004 {
            let table = state.plain.scaled(by: gain)
            guard screens.write(table, to: id), screens.table(id)?.matches(table) == true else {
                // Put it back also when this was the first try.
                state.sent = table
                states[id] = state
                release(id)
                return refuse(id, "This display doesn't go along with it.")
            }
            state.sent = table
            state.gain = gain
        }
        states[id] = state
        return state.gain
    }

    private func refuse(_ id: UInt32, _ why: String) -> Double { refused[id] = why; return 1 }
    private func release(_ id: UInt32) {
        guard let state = states.removeValue(forKey: id) else { return }
        // Only its own table is taken away again.
        if state.sent != nil { _ = screens.write(state.plain, to: id) }
        screens.light(id, false)
    }

    private func schedule(_ seconds: TimeInterval) {
        let busy = isDark || isOn && levels.values.contains { $0 > 100 }
        guard busy else { timer?.invalidate(); timer = nil; return }
        if let timer, timer.isValid, timer.timeInterval == seconds { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.update() }
        }
        timer?.tolerance = seconds / 5
    }

    private func set(isOn on: Bool) {
        isOn = on
        defaults.set(on, forKey: "extraBrightness.on")
        startClock()
    }
    private func startClock() { endsAt = isOn && minutes > 0 ? now().addingTimeInterval(Double(minutes) * 60) : nil }
    private func saveLevels() {
        defaults.set(levels, forKey: "extraBrightness.levels")
    }
}
