import AppKit
import FanKit

struct FanPreset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var modes: [Int: FanMode]
}

struct FanSensorValue: Identifiable, Equatable {
    let id: String
    let name: String
    let celsius: Double
}

enum FanMenuBarReading: String, CaseIterable, Identifiable {
    case none, speed, cpu
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "Battery only"
        case .speed: return "Fan speed"
        case .cpu: return "CPU temperature"
        }
    }
}

@MainActor
final class FanController: ObservableObject {
    enum Helper: Equatable { case unknown, missing, outdated, silent, ready }

    @Published private(set) var fans: [FanReading] = []
    @Published private(set) var sensors: [FanSensorValue] = []
    @Published private(set) var helper = Helper.unknown
    @Published private(set) var holding = false
    @Published private(set) var hot = false
    @Published private(set) var working = false
    @Published private(set) var problem: String?
    /// Two apps setting the same fans would keep undoing each other.
    @Published private(set) var otherAppRunning = false
    @Published private(set) var modes: [Int: FanMode] = [:]
    @Published private(set) var presets: [FanPreset] = []
    @Published private var together: Bool { didSet { defaults.set(together, forKey: "fans.together") } }
    @Published var fahrenheit: Bool { didSet { defaults.set(fahrenheit, forKey: "fans.fahrenheit") } }
    @Published var menuBar: FanMenuBarReading { didSet { defaults.set(menuBar.rawValue, forKey: "fans.menuBar"); schedule() } }

    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "wattwind.fans", qos: .userInitiated)
    private let link: FanLink
    private let otherApp: String
    private let isInstalled: () -> Bool
    private let hardware = MacFanHardware()
    private var viewers: Set<String> = []
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var lastSpeeds: [Int: Double] = [:]
    private var asleep = false, busy = false

    init(defaults: UserDefaults = .standard, link: FanLink = FanLink(), otherApp: String = "com.crystalidea.macsfancontrol",
         isInstalled: @escaping () -> Bool = { FanHelperInstaller.isInstalled }) {
        self.defaults = defaults
        self.link = link
        self.otherApp = otherApp
        self.isInstalled = isInstalled
        together = defaults.object(forKey: "fans.together") as? Bool ?? true
        fahrenheit = defaults.object(forKey: "fans.fahrenheit") as? Bool ?? (Locale.current.measurementSystem == .us)
        menuBar = FanMenuBarReading(rawValue: defaults.string(forKey: "fans.menuBar") ?? "") ?? .none
        modes = Self.load("fans.modes", from: defaults) ?? [:]
        presets = Self.load("fans.presets", from: defaults) ?? []
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleep() }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.asleep = false; self?.refresh() }
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lookForOtherApp() }
            }
        }
        lookForOtherApp()
        if wantsControl { checkHelper() }
        schedule()
        refresh()
    }

    // MARK: What people see

    var available: Bool { !fans.isEmpty }
    var wantsControl: Bool { modes.values.contains { $0 != .automatic } }
    var canChange: Bool { helper == .ready && !otherAppRunning }
    /// A speed is set, but not by this app.
    var setElsewhere: Bool { !holding && fans.contains { $0.manual } }
    var cpu: Double? { sensors.first { $0.id == "cpu" }?.celsius }

    func name(of fan: FanReading) -> String {
        fans.count == 2 ? (fan.id == 0 ? "Left fan" : "Right fan") : fans.count == 1 ? "Fan" : "Fan \(fan.id + 1)"
    }
    func label(_ celsius: Double) -> String { FanTemperature.label(celsius, fahrenheit: fahrenheit) }
    func mode(of fan: Int) -> FanMode { modes[fan] ?? .automatic }

    /// One set of controls for every fan, unless they are set differently.
    var runsTogether: Bool { together && fans.allSatisfy { mode(of: $0.id) == mode(of: fans[0].id) } }
    func setTogether(_ value: Bool) {
        together = value
        if value, let first = fans.first, !runsTogether { setAll(mode(of: first.id)) }
    }

    var presetName: String {
        let current = fans.map { mode(of: $0.id) }
        if current.allSatisfy({ $0 == .automatic }) { return "Automatic" }
        if current.allSatisfy({ $0 == .fullSpeed }) { return "Full speed" }
        return presets.first { preset in fans.allSatisfy { preset.modes[$0.id] ?? .automatic == mode(of: $0.id) } }?.name ?? "Custom"
    }

    var menuBarText: String? {
        switch menuBar {
        case .none: return nil
        case .speed: return fans.map(\.rpm).max().map { "\(Int($0.rounded()).formatted()) rpm" }
        case .cpu: return cpu.map(label)
        }
    }

    var status: String {
        if !available { return "This Mac has no fans, or they can't be read." }
        if hot { return "The processor is very hot, so the fans are at full speed until it cools." }
        if holding { return "Wattwind is setting the fans." }
        if otherAppRunning { return "Macs Fan Control is running. Quit it to set the fans here." }
        if setElsewhere { return "Another app has set the fan speed." }
        if wantsControl && helper != .ready { return "Your fan settings are waiting for fan control to be turned on." }
        return "macOS is choosing the fan speeds."
    }

    // MARK: What people change

    func set(_ mode: FanMode, for fan: Int) { modes[fan] = mode; modesChanged() }
    func setAll(_ mode: FanMode) { modes = Dictionary(uniqueKeysWithValues: fans.map { ($0.id, mode) }); modesChanged() }
    func apply(_ preset: FanPreset) { modes = preset.modes; modesChanged() }
    func savePreset(named name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        presets.removeAll { $0.name == clean }
        presets.append(FanPreset(name: clean, modes: modes))
        Self.save(presets, "fans.presets", in: defaults)
    }
    func delete(_ preset: FanPreset) {
        presets.removeAll { $0.id == preset.id }
        Self.save(presets, "fans.presets", in: defaults)
    }

    private func modesChanged() {
        Self.save(modes, "fans.modes", in: defaults)
        lastSpeeds = [:]
        problem = nil
        schedule()
        if !wantsControl && setElsewhere && canChange { returnToMac() } else { refresh() }
    }

    /// Clears a speed some other app left behind.
    func returnToMac() {
        queue.async { [link] in _ = link.ask(.automatic); link.hangUp() }
        refresh()
    }

    func quitOtherApp() {
        NSRunningApplication.runningApplications(withBundleIdentifier: otherApp).forEach { $0.terminate() }
    }

    func turnOn() { change { await FanHelperInstaller.install() } }
    func turnOff() {
        setAll(.automatic)
        change { await FanHelperInstaller.remove() }
    }
    private func change(_ work: @escaping () async -> FanHelperInstaller.Outcome) {
        guard !working else { return }
        working = true; problem = nil
        Task {
            let outcome = await work()
            working = false
            if case .failed(let text) = outcome { problem = text }
            queue.async { [link] in link.hangUp() }
            checkHelper()
        }
    }

    // MARK: Keeping up

    /// Reads often only while someone is looking or a speed is being held.
    func watch(_ viewer: String, _ visible: Bool) {
        if visible { viewers.insert(viewer) } else { viewers.remove(viewer) }
        schedule()
        if visible { checkHelper(); refresh() }
    }

    func checkHelper() {
        guard isInstalled() else { helper = .missing; return }
        queue.async { [weak self, link] in
            let answer = link.ask(.hello)
            let state: Helper = answer == "ok version \(FanWire.version)" ? .ready : answer == nil ? .silent : .outdated
            Task { @MainActor [weak self] in
                guard let self else { return }
                let before = self.helper
                self.helper = state
                if before != state { self.refresh() }
            }
        }
    }

    private func lookForOtherApp() {
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: otherApp).isEmpty
        if running != otherAppRunning { otherAppRunning = running; refresh() }
    }

    private func schedule() {
        timer?.invalidate(); timer = nil
        let wait: Double? = wantsControl || !viewers.isEmpty ? 3 : menuBar != .none ? 10 : nil
        guard let wait else { return }
        let timer = Timer(timeInterval: wait, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        timer.tolerance = wait / 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func sleep() {
        asleep = true
        guard holding else { return }
        queue.sync { [link] in _ = link.ask(.automatic); link.hangUp() }
        setHolding(false)
    }

    func refresh() {
        guard let hardware, !busy, !asleep else { return }
        busy = true
        let modes = modes, last = lastSpeeds, wasHolding = holding, allowed = canChange && wantsControl
        queue.async { [weak self, link] in
            let fans = hardware.fans()
            let sensors = FanSensor.known.compactMap { sensor in
                sensor.celsius(hardware).map { FanSensorValue(id: sensor.id, name: sensor.name, celsius: $0) }
            }
            var speeds: [Int: Double] = [:]
            if allowed {
                for fan in fans {
                    guard let speed = FanPolicy.speed(modes[fan.id] ?? .automatic, fan: fan, celsius: { id in
                        sensors.first { $0.id == id }?.celsius
                    }) else { continue }
                    if case .temperature = modes[fan.id] { speeds[fan.id] = FanPolicy.eased(from: last[fan.id], to: speed) }
                    else { speeds[fan.id] = speed }
                }
            }
            var answer: String? = nil
            if !speeds.isEmpty { answer = link.ask(.hold(speeds)) }
            else if wasHolding { _ = link.ask(.automatic); link.hangUp() }
            let asked = !speeds.isEmpty, wanted = speeds
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.busy = false
                // The speeds still get set, but nothing is redrawn while nobody can see it.
                if !self.viewers.isEmpty || self.menuBar != .none || self.fans.isEmpty {
                    if self.fans != fans { self.fans = fans }
                    if self.sensors != sensors { self.sensors = sensors }
                }
                self.lastSpeeds = wanted
                let accepted = asked && answer?.hasPrefix("ok") == true
                self.setHolding(accepted)
                self.hot = answer == "ok hot"
                if accepted { self.problem = nil }
                if asked && !accepted {
                    self.problem = answer.map { "The fan helper said: \($0.replacingOccurrences(of: "error ", with: ""))." }
                    self.checkHelper()
                }
                if self.modes != modes { self.refresh() } // Changed while this was running.
            }
        }
    }

    private func setHolding(_ value: Bool) {
        if holding != value { holding = value }
        if value, activity == nil {
            // Without this macOS may slow the app's timer, and the helper would think it had gone.
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Setting fan speeds")
        } else if !value, let running = activity {
            ProcessInfo.processInfo.endActivity(running); activity = nil
        }
    }

    private static func load<T: Decodable>(_ key: String, from defaults: UserDefaults) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private static func save<T: Encodable>(_ value: T, _ key: String, in defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
}
