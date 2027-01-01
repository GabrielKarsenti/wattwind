import Foundation

// The real controller on pretend displays. No screen changes.
@MainActor final class Pretend: BoostScreens {
    var all: [BoostScreen]
    var tables: [UInt32: LightTable] = [:], lights: Set<UInt32> = [], room = 1.0, writes = 0
    var vividIsOpen = false, isHot = false
    /// A display that cuts everything off at 1.
    var clips = false
    static let normal: LightTable = { let line = (0..<1024).map { Float($0) / 1023 }; return LightTable(red: line, green: line, blue: line) }()
    init(_ screens: [BoostScreen]) { all = screens; for one in screens { tables[one.id] = Self.normal } }
    func list() -> [BoostScreen] { all }
    func headroom(_ id: UInt32) -> Double { lights.contains(id) ? room : 1 }
    func table(_ id: UInt32) -> LightTable? { tables[id] }
    func write(_ table: LightTable, to id: UInt32) -> Bool {
        writes += 1
        // macOS 27 does this to a table as long as its own.
        let cut = clips || table.red.count == 1024
        func kept(_ channel: [Float]) -> [Float] { cut ? channel.map { min(1, $0) } : channel }
        tables[id] = LightTable(red: kept(table.red), green: kept(table.green), blue: kept(table.blue))
        return true
    }
    func light(_ id: UInt32, _ on: Bool) { if on { lights.insert(id) } else { lights.remove(id) } }
    /// After a key macOS fades for a moment, and takes no other brightness until it is there.
    var fades = false
    func setBase(_ percent: Double, for id: UInt32) { if !fades { putBack(percent, for: id) } }
    func putBack(_ percent: Double, for id: UInt32) { all[all.firstIndex { $0.id == id }!].base = percent; fades = false }
    func key(_ percent: Double) { putBack(percent, for: 1); fades = true }
    func white(_ id: UInt32 = 1) -> Double { Double(tables[id]!.white) }
}

@MainActor func checks() {
    var passed = 0
    func check(_ what: String, _ ok: Bool, line: Int = #line) { precondition(ok, "\(what), line \(line)"); passed += 1 }
    func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.011 }
    let suite = "Wattwind-Extra-Test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    var time = Date(timeIntervalSince1970: 1_000_000)
    let mac = BoostScreen(id: 1, key: "mac", builtIn: true, potential: 16, base: 100)
    let desk = BoostScreen(id: 2, key: "desk", builtIn: false, inUse: false, potential: 1, base: 60)
    let hdr = BoostScreen(id: 3, key: "hdr", builtIn: false, inUse: false, potential: 4, base: 60)
    func fresh(_ screens: [BoostScreen], keep: Bool = false) -> (ExtraBrightnessController, Pretend) {
        if !keep { defaults.removePersistentDomain(forName: suite) }
        let pretend = Pretend(screens)
        return (ExtraBrightnessController(screens: pretend, defaults: defaults, now: { time }), pretend)
    }

    // The rules.
    check("75% is macOS's own", ExtraBrightness.split(75) == (75, 1))
    check("150% is all of it and half again", ExtraBrightness.split(150) == (100, 1.5))
    check("Nothing past 200%", ExtraBrightness.split(900) == (100, 2) && ExtraBrightness.split(.nan) == (100, 1))
    check("Never past the headroom", ExtraBrightness.gain(wanted: 1.8, headroom: 1.4) == 1.4 && ExtraBrightness.gain(wanted: 1.8, headroom: 0) == 1)
    check("Key steps", ExtraBrightness.stepped(100, up: true, fine: false) == 106.25 && ExtraBrightness.stepped(150, up: false, fine: false) == 143.75)
    check("Key steps end", ExtraBrightness.stepped(200, up: true, fine: false) == 200 && ExtraBrightness.stepped(103, up: false, fine: false) == 100)
    check("Small key steps", ExtraBrightness.stepped(100, up: true, fine: true) == 101.5625)
    check("To the next step", ExtraBrightness.stepped(103, up: true, fine: false) == 106.25)
    check("One entry more than the display", Pretend.normal.scaled(by: 1.5).red.count == 1025 && near(Double(Pretend.normal.scaled(by: 1.5).white), 1.5))
    check("Its shape stays", Pretend.normal.scaled(by: 1).matches(Pretend.normal) && !Pretend.normal.scaled(by: 1.1).matches(Pretend.normal))

    // On, as macOS makes room, and off.
    var (extra, screens) = fresh([mac])
    check("Off at first", !extra.isOn && screens.writes == 0 && screens.lights.isEmpty)
    screens.setBase(60, for: 1)
    extra.turn(on: true)
    check("It asks for room first", screens.lights == [1] && screens.white() == 1 && screens.all[0].base == 100)
    screens.room = 1.2; extra.update()
    check("Only as far as there is room", near(screens.white(), 1.2) && near(extra.gains[1]!, 1.2))
    screens.room = 3; extra.update()
    check("150% to begin with", near(screens.white(), 1.5) && near(extra.shown(1, base: 100), 150) && extra.note == nil)
    let writes = screens.writes
    extra.update(); extra.update()
    check("Nothing to do, nothing done", screens.writes == writes)
    extra.turn(on: false)
    check("Off puts it back", screens.tables[1] == Pretend.normal && screens.lights.isEmpty && screens.all[0].base == 60)

    // The slider.
    extra.set(180, for: 1)
    check("The slider does nothing extra while it is off", screens.white() == 1 && screens.all[0].base == 100)
    extra.turn(on: true)
    check("Then it is at what was asked", near(screens.white(), 1.8))
    extra.set(101, for: 1)
    check("100% is easy to hit", screens.white() == 1 && screens.lights.isEmpty && screens.all[0].base == 100)
    extra.set(40, for: 1)
    check("Down to 40%", screens.all[0].base == 40 && screens.white() == 1 && extra.isOn)
    extra.set(160, for: 1)
    check("And up again", screens.all[0].base == 100 && near(screens.white(), 1.6))

    // What macOS and other apps do meanwhile.
    screens.tables[1] = Pretend.normal; extra.update()
    check("After macOS resets the table", near(screens.white(), 1.6))
    var warm = Pretend.normal
    warm.blue = warm.blue.map { $0 * 0.6 }
    screens.tables[1] = warm; extra.update()
    check("Night colors stay under it", near(Double(screens.tables[1]!.red.last!), 1.6) && near(Double(screens.tables[1]!.blue.last!), 0.96))
    extra.turn(on: false)
    check("And stay after it", screens.tables[1] == warm)
    screens.tables[1] = Pretend.normal; extra.turn(on: true)
    screens.tables[1] = Pretend.normal.scaled(by: 1.3); extra.update()
    check("Another app that boosts is left alone", near(screens.white(), 1.3) && screens.lights.isEmpty && extra.note != nil)
    extra.update(); extra.update()
    check("Also later", near(screens.white(), 1.3) && extra.note != nil)
    extra.turn(on: false); screens.tables[1] = Pretend.normal; extra.turn(on: true)
    check("Turning it on tries again", near(screens.white(), 1.6) && extra.note == nil)
    for part in 1...6 { var other = Pretend.normal; other.green = other.green.map { $0 * (1 - Float(part) * 0.05) }; screens.tables[1] = other; extra.update() }
    check("No tug of war", screens.lights.isEmpty && extra.note != nil && screens.white() <= 1)

    (extra, screens) = fresh([mac]); screens.room = 3; screens.clips = true
    extra.turn(on: true); extra.update()
    check("A display that cuts it off is put back", screens.white() == 1 && near(Double(screens.tables[1]!.red[512]), 0.5) && screens.lights.isEmpty && extra.note != nil)

    // macOS says no.
    (extra, screens) = fresh([mac])
    extra.turn(on: true)
    time += 6; extra.update()
    check("No room is said", screens.white() == 1 && extra.note?.contains("any extra brightness") == true)
    screens.room = 1.3; extra.update()
    check("Some room is said", near(screens.white(), 1.3) && extra.note?.contains("At 130%") == true)
    screens.room = 4; extra.update()
    check("Then nothing is", near(screens.white(), 1.5) && extra.note == nil)

    // Reasons to wait. It comes back by itself.
    for (what, begin, end) in [
        ("battery", { extra.power(onBattery: true, percent: 20, saverDims: false) }, { extra.power(onBattery: true, percent: 21, saverDims: false) }),
        ("battery, until it is plugged in", { extra.power(onBattery: true, percent: 5, saverDims: false) }, { extra.power(onBattery: false, percent: 5, saverDims: false) }),
        ("dimming on battery", { extra.power(onBattery: true, percent: 90, saverDims: true) }, { extra.power(onBattery: false, percent: 90, saverDims: true) }),
        ("heat", { screens.isHot = true; extra.update() }, { screens.isHot = false; extra.update() }),
        ("Vivid", { screens.vividIsOpen = true; extra.update() }, { screens.vividIsOpen = false; extra.update() }),
        ("the lid", { screens.all[0].lit = false; extra.update() }, { screens.all[0].lit = true; extra.update() }),
        ("a screen turned down by Noctal", { screens.setBase(0, for: 1); extra.baseChanged(1, to: 0) }, { screens.setBase(100, for: 1); extra.baseChanged(1, to: 100) }),
    ] as [(String, () -> Void, () -> Void)] {
        begin()
        check("It waits for \(what)", screens.white() == 1 && screens.lights.isEmpty && extra.isOn)
        end()
        check("And goes on after \(what)", near(screens.white(), 1.5) && extra.note == nil)
    }
    extra.batteryLimit = 0; extra.power(onBattery: true, percent: 3, saverDims: false)
    check("Unless it never waits", near(screens.white(), 1.5))
    screens.setBase(0, for: 1); extra.baseChanged(1, to: 0)
    check("A dark screen stays dark", screens.all[0].base == 0)
    screens.setBase(100, for: 1)

    // By itself.
    extra.minutes = 30; time += 29 * 60; extra.update()
    check("Still on after 29 minutes", extra.isOn)
    time += 61; extra.update()
    check("Off after 30", !extra.isOn && screens.white() == 1)

    // The keys.
    (extra, screens) = fresh([mac]); screens.room = 3
    var steps: [Double] = []
    extra.onStep = { steps.append($0) }
    check("At 100% the key is Wattwind's", extra.wantsUp && !extra.wantsDown)
    screens.setBase(93.75, for: 1)
    check("Below it is macOS's", !extra.wantsUp)
    screens.setBase(100, for: 1)
    extra.step(up: true, fine: false)
    check("One press past 100%", extra.isOn && near(screens.white(), 1.0625) && steps == [106.25] && extra.wantsDown)
    extra.step(up: true, fine: false); extra.step(up: false, fine: false); extra.step(up: false, fine: false)
    check("And back down to 100%", screens.white() == 1 && !extra.wantsDown && extra.wantsUp)
    extra.showsLevel = false; extra.step(up: true, fine: false)
    check("Without showing it", steps.count == 4)
    extra.usesKeys = false
    check("Without the keys", !extra.wantsUp && !extra.wantsDown)
    extra.usesKeys = true; extra.power(onBattery: true, percent: 10, saverDims: false)
    check("The keys are macOS's while it waits", !extra.wantsUp && !extra.wantsDown)

    // Darker than the lowest.
    (extra, screens) = fresh([mac, desk]); screens.room = 3
    extra.turn(on: true); extra.turn(dark: true)
    check("Half as dark, on both, without HDR", near(screens.white(1), 0.5) && near(screens.white(2), 0.5) && screens.lights.isEmpty)
    extra.darkness = 20
    check("Darker", near(screens.white(1), 0.2))
    extra.update()
    check("It stays", near(screens.white(1), 0.2) && extra.note == nil)
    extra.turn(dark: false)
    check("And back to extra", near(screens.white(1), 1.5) && screens.tables[2] == Pretend.normal)
    extra.turn(dark: true); extra.turn(on: false); extra.turn(on: true)
    check("Turning on extra ends the dark", !extra.isDark && near(screens.white(1), 1.5))

    // More displays.
    (extra, screens) = fresh([mac, desk, hdr]); screens.room = 3
    extra.turn(on: true)
    check("Only displays with HDR", near(screens.white(1), 1.5) && screens.white(2) == 1 && near(screens.white(3), 1.5) && screens.all[1].base == 60)
    extra.which = .builtIn
    check("Only the MacBook's", near(screens.white(1), 1.5) && screens.white(3) == 1)
    extra.which = .external
    check("Only external ones", screens.white(1) == 1 && near(screens.white(3), 1.5))
    extra.which = .inUse
    check("The one in use", near(screens.white(1), 1.5) && screens.white(3) == 1)
    extra.which = .all; extra.use("hdr", false)
    check("Not that one", screens.white(3) == 1)
    extra.use("hdr", true); extra.set(120, for: 3)
    check("Each its own", near(screens.white(1), 1.5) && near(screens.white(3), 1.2))
    extra.keepsTogether = true; extra.set(170, for: 1)
    check("Or all the same", near(screens.white(3), 1.7) && screens.all[1].base == 100)
    screens.setBase(50, for: 1); extra.baseChanged(1, to: 50)
    check("Also macOS's own slider", screens.all.allSatisfy { $0.base == 50 })
    screens.all.removeLast(); extra.update()
    check("Unplugged", !screens.lights.contains(3))
    extra.stop()
    check("Quitting puts all back", screens.tables[1] == Pretend.normal && screens.lights.isEmpty)
    extra.update(); extra.turn(on: false); extra.turn(on: true)
    check("And nothing after that", screens.tables[1] == Pretend.normal && screens.lights.isEmpty)

    // macOS answers the key for darker too, before or after this app does.
    (extra, screens) = fresh([mac]); screens.room = 3; extra.update(); extra.set(150, for: 1); extra.turn(on: true)
    extra.step(up: false, fine: false); screens.key(93.75); extra.baseChanged(1, to: 93.75)
    check("Darker takes one step, not two", screens.all[0].base == 100 && extra.level("mac") == 143.75)
    extra.baseChanged(1, to: 100); time += 5
    screens.key(97); extra.baseChanged(1, to: 97); time += 0.05
    screens.key(93.75); extra.baseChanged(1, to: 93.75); time += 0.05
    extra.step(up: false, fine: false)
    check("Also when macOS was first", screens.all[0].base == 100 && extra.level("mac") == 137.5)
    time += 5; extra.baseChanged(1, to: 100); screens.key(93.75)
    extra.step(up: false, fine: false); extra.baseChanged(1, to: 93.75)
    check("And when the news of it comes late", screens.all[0].base == 100 && extra.level("mac") == 131.25)
    time += 5; extra.baseChanged(1, to: 100)
    screens.setBase(70, for: 1); extra.baseChanged(1, to: 70)
    check("A hand on macOS's slider counts", screens.all[0].base == 70)
    time += 5; extra.step(up: false, fine: false)
    check("And stays", screens.all[0].base == 70 && extra.level("mac") == 125)

    // The shortcut.
    (extra, screens) = fresh([mac]); screens.room = 3; extra.toggle(); extra.update()
    check("The shortcut turns it on", near(screens.white(), 1.5))
    extra.set(175, for: 1); extra.toggle(); extra.toggle(); extra.update()
    check("And on again as bright as it was", near(screens.white(), 1.75))
    while extra.level("mac") > 100 { extra.step(up: false, fine: false) }
    check("All the way down with the key", screens.white() == 1 && extra.isOn)
    extra.toggle(); extra.update()
    check("Then the shortcut adds it again at once", near(screens.white(), 1.75) && extra.isOn)
    extra.toggle()
    check("And takes it away", screens.white() == 1 && !extra.isOn)

    // The next start.
    (extra, screens) = fresh([mac]); screens.room = 3; extra.set(140, for: 1); extra.turn(on: true)
    (extra, screens) = fresh([mac], keep: true); screens.room = 3; extra.update()
    check("On again as it was", extra.isOn && near(screens.white(), 1.4))
    extra.atLaunch = .off
    (extra, screens) = fresh([mac], keep: true); extra.update()
    check("Or off", !extra.isOn && screens.writes == 0)
    extra.atLaunch = .on
    (extra, screens) = fresh([mac], keep: true); screens.room = 3; extra.update()
    check("Or on", extra.isOn && near(screens.white(), 1.4))
    defaults.set(["mac": 5000.0], forKey: "extraBrightness.levels"); defaults.set(-3.0, forKey: "extraBrightness.darkness")
    (extra, screens) = fresh([mac], keep: true)
    check("Nonsense in the settings", extra.level("mac") == 100 && extra.darkness == 10)
    print("Extra brightness: \(passed) checks passed")
}
MainActor.assumeIsolated { checks() }
