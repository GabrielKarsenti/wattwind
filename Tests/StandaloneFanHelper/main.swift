import AppKit

// The app's own controller talking to the real helper program, which launchd
// starts as it would for real. The helper's fans are pretend ones.
let folder = CommandLine.arguments[1]
let defaults = UserDefaults(suiteName: "wattwind.fan.check")!
defaults.removePersistentDomain(forName: "wattwind.fan.check")
var passed = 0, failed = 0
@MainActor func wait(_ seconds: Double, until done: () -> Bool) {
    let end = Date().addingTimeInterval(seconds)
    while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
}
func held() -> String { (try? String(contentsOfFile: folder + "/log", encoding: .utf8)) ?? "nothing yet" }
func helperRunning() -> Bool {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep"); p.arguments = ["-f", folder + "/helper"]
    p.standardOutput = FileHandle.nullDevice; try! p.run(); p.waitUntilExit(); return p.terminationStatus == 0
}
@MainActor func check(_ name: String, within seconds: Double = 5, _ ok: () -> Bool) {
    wait(seconds, until: ok)
    if ok() { passed += 1 } else { failed += 1; print("FAILED: \(name) — fans: \(held())") }
}

MainActor.assumeIsolated {
    let path = folder + "/s.sock"
    var installed = false
    let fans = FanController(defaults: defaults, link: FanLink(path: path), otherApp: "no.such.app", isInstalled: { installed })
    check("reads this Mac's fans") { fans.available }
    fans.watch("check", true)
    check("says the helper is missing") { fans.helper == .missing && !fans.canChange }
    fans.setAll(.fullSpeed)
    wait(1, until: { false })
    check("does nothing without the helper") { !fans.holding && held() == "nothing yet" }
    fans.setAll(.automatic)
    installed = true
    fans.checkHelper()
    check("finds the helper") { fans.helper == .ready && fans.canChange }
    check("the helper may quit while nothing is held") { !fans.holding }

    fans.setAll(.fixed(rpm: 3000))
    check("holds a set speed") { fans.holding && held() == "3000 3000" }
    fans.set(.fixed(rpm: 3400), for: 1)
    check("one fan on its own") { held() == "3000 3400" }
    fans.set(.automatic, for: 0)
    check("one fan back to macOS") { held() == "auto 3400" && fans.holding }
    fans.savePreset(named: " Quiet ")
    check("names the preset") { fans.presetName == "Quiet" }
    fans.setAll(.fullSpeed)
    check("full speed") { held() == "5300 5800" || held() == "5300 5776" }
    let other = FanLink(path: path)
    check("a second app is refused") { other.ask(.hold([0: 2000]))?.hasPrefix("error") == true }
    fans.setAll(.temperature(sensor: "cpu", start: 1, full: 2))
    check("follows a temperature") { held().hasPrefix("53") && fans.holding }
    fans.apply(fans.presets[0])
    check("uses a preset") { held() == "auto 3400" }

    let kill = Process(); kill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill"); kill.arguments = ["-KILL", "-f", folder + "/helper"]
    try! kill.run(); kill.waitUntilExit()
    try? "gone".write(toFile: folder + "/log", atomically: true, encoding: .utf8)
    check("carries on if the helper crashes", within: 10) { held() == "auto 3400" && fans.holding && fans.problem == nil }

    fans.setAll(.automatic)
    check("gives the fans back") { held() == "auto auto" && !fans.holding }
    fans.watch("check", false)
    check("the helper quits when it isn't needed", within: 22) { !helperRunning() }
    check("settings are kept") { FanController(defaults: defaults, link: FanLink(path: path), otherApp: "no.such.app", isInstalled: { false }).presets.map(\.name) == ["Quiet"] }
}
defaults.removePersistentDomain(forName: "wattwind.fan.check")
print(failed == 0 ? "PASS: \(passed) checks of the app and the fan helper together." : "\(failed) failed, \(passed) passed")
exit(failed == 0 ? 0 : 1)
