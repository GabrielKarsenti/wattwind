import SwiftUI

// Replace hardware only; exercise the production controller and persistence.
struct BrightnessDisplay { var id: UInt32; var builtIn: Bool; var percent: Double? }
@MainActor final class DisplayBrightnessController {
    var displays = [BrightnessDisplay(id: 1, builtIn: true, percent: 90)]
    var error: String?
    var writes: [Double] = []
    var failWrites = false
    func refresh() {}
    func setBrightness(_ percent: Double, for id: UInt32) {
        if failWrites { error = "Unavailable"; return }
        error = nil; displays[0].percent = percent; writes.append(percent)
    }
}
enum PowerSourceReader {
    struct State { let isOnBattery = true }
    static func current() -> State { .init() }
}
@MainActor func checks() {
    let suite = "Wattwind-Saver-Test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let hardware = DisplayBrightnessController()
    let saver = BatterySaverController(brightness: hardware, defaults: defaults)
    saver.update(onBattery: true)
    precondition(hardware.writes.isEmpty)
    saver.enabled = true
    precondition(hardware.displays[0].percent == 50 && hardware.writes == [50])
    saver.update(onBattery: true)
    precondition(hardware.writes == [50], "Repeated updates fought the user")
    saver.update(onBattery: false)
    precondition(hardware.displays[0].percent == 90, "AC did not restore original brightness")
    saver.update(onBattery: true)
    hardware.displays[0].percent = 35
    saver.enabled = false
    precondition(hardware.displays[0].percent == 35, "Disabled saver overwrote manual brightness")
    saver.enabled = true
    precondition(hardware.displays[0].percent == 35, "Saver raised a dim display")
    saver.enabled = false
    hardware.displays[0].percent = 90
    saver.enabled = true
    let recovered = BatterySaverController(brightness: hardware, defaults: defaults)
    recovered.update(onBattery: true)
    precondition(hardware.displays[0].percent == 50)
    recovered.enabled = false
    precondition(hardware.displays[0].percent == 90, "Restart lost restore state")
    recovered.enabled = true
    hardware.displays[0].percent = 75
    recovered.update(onBattery: false)
    precondition(hardware.displays[0].percent == 75, "AC restore overwrote an override")
    hardware.displays[0].percent = 90
    recovered.update(onBattery: true)
    hardware.failWrites = true
    recovered.enabled = false
    precondition(recovered.status == "Waiting to restore previous brightness")
    hardware.failWrites = false
    recovered.update(onBattery: false)
    precondition(hardware.displays[0].percent == 90 && recovered.status == "Off")
    precondition(defaults.object(forKey: "batterySaver.original") == nil)
    print("PASS: saver is opt-in; dim/restore on power transitions; never raise or fight manual changes; restart recovery; failed restore retries safely and clears ownership.")
}
MainActor.assumeIsolated { checks() }
