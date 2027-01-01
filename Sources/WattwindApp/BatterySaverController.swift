import SwiftUI
import WattwindCore

@MainActor
final class BatterySaverController: ObservableObject {
    @Published var enabled: Bool {
        didSet {
            guard oldValue != enabled else { return }
            defaults.set(enabled, forKey: "batterySaver.enabled")
            reconcile(force: true)
        }
    }
    @Published var brightnessCap: Double {
        didSet {
            guard oldValue != brightnessCap else { return }
            defaults.set(brightnessCap, forKey: "batterySaver.cap")
            reconcile(force: true)
        }
    }
    @Published private(set) var status = "Off"
    private let defaults: UserDefaults
    private let brightness: DisplayBrightnessController
    private var onBattery: Bool?
    private var original: Double?
    private var applied: Double?

    init(brightness: DisplayBrightnessController, defaults: UserDefaults = .standard) {
        self.brightness = brightness
        self.defaults = defaults
        enabled = defaults.bool(forKey: "batterySaver.enabled")
        let cap = defaults.object(forKey: "batterySaver.cap") as? Double ?? 50
        brightnessCap = cap.isFinite ? min(80, max(20, cap)) : 50
        original = defaults.object(forKey: "batterySaver.original") as? Double
        applied = defaults.object(forKey: "batterySaver.applied") as? Double
    }

    func update(onBattery: Bool) {
        let changed = self.onBattery != onBattery
        self.onBattery = onBattery
        reconcile(force: changed)
    }

    private func reconcile(force: Bool) {
        let battery = onBattery ?? PowerSourceReader.current().isOnBattery
        guard enabled && battery else {
            let restored = restoreIfUnchanged()
            setStatus(restored ? (enabled ? "Ready — activates when unplugged" : "Off") : "Waiting to restore previous brightness")
            return
        }
        guard force else { return }
        brightness.refresh()
        guard let display = brightness.displays.first(where: { $0.builtIn }), let current = display.percent else {
            setStatus("Built-in brightness unavailable")
            return
        }
        if let applied, original != nil,
           BrightnessSaverPolicy.shouldRestore(current: current, applied: applied), abs(current - brightnessCap) <= 0.5 {
            // Recover our ownership after an app restart without another write.
            setStatus("Active — capped at \(Int(brightnessCap))%")
            return
        }
        guard let target = BrightnessSaverPolicy.target(current: current, cap: brightnessCap, enabled: enabled, onBattery: battery) else {
            setStatus("Display already at or below \(Int(brightnessCap))%")
            return
        }
        let restoreTo = applied.map { BrightnessSaverPolicy.shouldRestore(current: current, applied: $0) } == true ? (original ?? current) : current
        brightness.setBrightness(target, for: display.id)
        guard brightness.error == nil else { setStatus("Could not change brightness"); return }
        original = restoreTo
        applied = target
        defaults.set(restoreTo, forKey: "batterySaver.original")
        defaults.set(target, forKey: "batterySaver.applied")
        setStatus("Active — capped at \(Int(target))%")
    }

    private func restoreIfUnchanged() -> Bool {
        guard let original, let applied else { return true }
        brightness.refresh()
        guard let display = brightness.displays.first(where: { $0.builtIn }), let current = display.percent else { return false }
        if BrightnessSaverPolicy.shouldRestore(current: current, applied: applied) {
            brightness.setBrightness(original, for: display.id)
            guard brightness.error == nil else { return false }
        }
        self.original = nil
        self.applied = nil
        defaults.removeObject(forKey: "batterySaver.original")
        defaults.removeObject(forKey: "batterySaver.applied")
        return true
    }
    private func setStatus(_ value: String) { if status != value { status = value } }
}

struct BatterySaverSettings: View {
    @ObservedObject var controller: BatterySaverController
    var body: some View {
        Section("Battery Saver") {
            Toggle("Dim built-in display automatically on battery", isOn: $controller.enabled)
            HStack {
                Text("Brightness limit")
                Slider(value: $controller.brightnessCap, in: 20...80, step: 5)
                Text("\(Int(controller.brightnessCap))%").monospacedDigit().frame(width: 40)
            }
            Text(controller.status).font(.caption).foregroundStyle(.secondary)
            Text("Applies when unplugging or enabling Battery Saver. Restores the previous brightness on power or when turned off, unless you changed it yourself. Extra brightness waits meanwhile.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
