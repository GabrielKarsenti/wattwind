import AppKit
import Carbon

/// A key combination that works in every app.
struct Shortcut: Codable, Equatable {
    var key: UInt32
    var modifiers: UInt32
    var name: String
    static let boost = Shortcut(key: UInt32(kVK_ANSI_B), modifiers: UInt32(controlKey | optionKey | cmdKey), name: "⌃⌥⌘B")
    static let dark = Shortcut(key: UInt32(kVK_ANSI_D), modifiers: UInt32(controlKey | optionKey | cmdKey), name: "⌃⌥⌘D")
}

/// The brightness keys past 100%, and three shortcuts. macOS hands these over without any extra permission.
@MainActor
final class ExtraBrightnessKeys: ObservableObject {
    enum Use: String, CaseIterable, Identifiable {
        case boost, dark, which
        var id: String { rawValue }
        var title: String {
            switch self {
            case .boost: "Extra brightness on or off"
            case .dark: "Darker than the lowest on or off"
            case .which: "Every display, or only the one in use"
            }
        }
        var normal: Shortcut? { switch self { case .boost: .boost; case .dark: .dark; case .which: nil } }
    }
    /// The brightness keys as plain keys. macOS's headers have no names for them.
    private static let up: UInt32 = 144, down: UInt32 = 145
    private static let fine = UInt32(shiftKey | optionKey)

    @Published private(set) var shortcuts: [Use: Shortcut] = [:]
    /// Shortcuts that another app already has.
    @Published private(set) var taken: Set<Use> = []
    private let extra: ExtraBrightnessController
    private var held: [UInt32: EventHotKeyRef] = [:]
    private var repeating: Timer?
    private static weak var current: ExtraBrightnessKeys?

    init(extra: ExtraBrightnessController) {
        self.extra = extra
        for use in Use.allCases {
            if let data = UserDefaults.standard.data(forKey: "extraBrightness.shortcut." + use.rawValue) {
                shortcuts[use] = try? JSONDecoder().decode(Shortcut?.self, from: data)
            } else { shortcuts[use] = use.normal }
        }
        Self.current = self
        var kinds = [kEventHotKeyPressed, kEventHotKeyReleased].map { EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0)) }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            MainActor.assumeIsolated { ExtraBrightnessKeys.current?.heard(id.id, pressed: pressed) }
            return noErr
        }, kinds.count, &kinds, nil, nil)
        for use in Use.allCases { hold(use) }
        refresh()
    }

    /// Takes the brightness keys only while macOS has nothing to do with them.
    func refresh() {
        hold(1, Self.up, 0, extra.wantsUp); hold(2, Self.up, Self.fine, extra.wantsUp)
        hold(3, Self.down, 0, extra.wantsDown); hold(4, Self.down, Self.fine, extra.wantsDown)
    }

    func set(_ shortcut: Shortcut?, for use: Use) {
        shortcuts[use] = shortcut
        UserDefaults.standard.set(try? JSONEncoder().encode(shortcut), forKey: "extraBrightness.shortcut." + use.rawValue)
        hold(use)
    }
    /// So that a combination can be typed to choose it again.
    func pause(_ paused: Bool) {
        for use in Use.allCases { if paused { letGo(Self.number(use)) } else { hold(use) } }
    }

    private static func number(_ use: Use) -> UInt32 { 10 + UInt32(Use.allCases.firstIndex(of: use)!) }
    private func hold(_ use: Use) {
        letGo(Self.number(use))
        taken.remove(use)
        guard let shortcut = shortcuts[use] else { return }
        if !hold(Self.number(use), shortcut.key, shortcut.modifiers, true) { taken.insert(use) }
    }
    @discardableResult private func hold(_ number: UInt32, _ key: UInt32, _ modifiers: UInt32, _ wanted: Bool) -> Bool {
        guard wanted else { letGo(number); return true }
        guard held[number] == nil else { return true }
        var key_: EventHotKeyRef?
        let status = RegisterEventHotKey(key, modifiers, EventHotKeyID(signature: 0x57415454, id: number), GetApplicationEventTarget(), 0, &key_)
        held[number] = key_
        return status == noErr && key_ != nil
    }
    private func letGo(_ number: UInt32) {
        if let key = held.removeValue(forKey: number) { UnregisterEventHotKey(key) }
    }

    private func heard(_ number: UInt32, pressed: Bool) {
        repeating?.invalidate(); repeating = nil
        guard pressed else { return }
        switch number {
        case 1, 2: step(up: true, fine: number == 2)
        case 3, 4: step(up: false, fine: number == 4)
        default:
            guard let use = Use.allCases.first(where: { Self.number($0) == number }) else { return }
            switch use {
            case .boost: extra.toggle()
            case .dark: extra.turn(dark: !extra.isDark)
            case .which: extra.which = extra.which == .all ? .inUse : .all
            }
        }
    }
    /// A key held down goes on, as it does in macOS.
    private func step(up: Bool, fine: Bool) {
        extra.step(up: up, fine: fine)
        var wait = 4
        repeating = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, up ? self.extra.wantsUp : self.extra.wantsDown else { timer.invalidate(); return }
                wait -= 1
                if wait <= 0 { self.extra.step(up: up, fine: fine) }
            }
        }
    }
}
