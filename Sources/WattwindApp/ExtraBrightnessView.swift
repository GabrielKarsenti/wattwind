import SwiftUI
import AppKit
import WattwindCore

/// The brightness of one display. With extra brightness on it goes on to 200%.
struct DisplaySlider: View {
    let display: BrightnessDisplay
    let percent: Double
    @ObservedObject var controller: DisplayBrightnessController
    @ObservedObject var extra: ExtraBrightnessController

    private var top: Double { extra.isOn && !extra.isDark && extra.canBoost(display.id) ? ExtraBrightness.top : 100 }
    private var shown: Double {
        min(top, extra.shown(display.id, base: controller.displays.first { $0.id == display.id }?.percent ?? percent))
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: shown > 100.5 ? "sun.max.fill" : "sun.max").accessibilityHidden(true)
            Slider(value: Binding(get: { shown }, set: { extra.set($0, for: display.id) }),
                   in: 0...top, onEditingChanged: controller.setEditing)
                .labelsHidden()
                .accessibilityLabel("\(display.name) brightness")
                .accessibilityValue("\(Int(shown.rounded())) percent")
                .accessibilityIdentifier("display-brightness-\(display.id)")
            Text("\(Int(shown.rounded()))%").monospacedDigit().frame(width: 38, alignment: .trailing)
        }
    }
}

/// The two switches that go with the sliders.
struct ExtraBrightnessSwitches: View {
    @ObservedObject var controller: DisplayBrightnessController
    @ObservedObject var extra: ExtraBrightnessController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if controller.displays.contains(where: { extra.canBoost($0.id) }) {
                Toggle("Extra brightness, up to 200%", isOn: Binding(get: { extra.isOn }, set: { extra.turn(on: $0) }))
                    .toggleStyle(.checkbox)
                    .help("Uses the brightness macOS keeps for HDR video. It takes more battery and makes the display warmer.")
            }
            Toggle("Darker than the lowest", isOn: Binding(get: { extra.isDark }, set: { extra.turn(dark: $0) }))
                .toggleStyle(.checkbox)
            if extra.isDark {
                HStack(spacing: 8) {
                    Image(systemName: "moon").accessibilityHidden(true)
                    Slider(value: $extra.darkness, in: 10...90).labelsHidden().accessibilityLabel("How much of the light stays")
                    Text("\(Int(extra.darkness.rounded()))%").monospacedDigit().frame(width: 38, alignment: .trailing)
                }
            }
            if let note = extra.note { Text(note).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

struct ExtraBrightnessSettings: View {
    @ObservedObject var controller: DisplayBrightnessController
    @ObservedObject var extra: ExtraBrightnessController
    @ObservedObject var keys: ExtraBrightnessKeys

    var body: some View {
        Section("Extra brightness") {
            ExtraBrightnessSwitches(controller: controller, extra: extra)
            Picker("Displays", selection: $extra.which) {
                ForEach(ExtraBrightnessController.Screens.allCases) { Text($0.title).tag($0) }
            }
            if controller.displays.count > 1 {
                ForEach(extra.all) { screen in
                    Toggle(controller.displays.first { $0.id == screen.id }?.name ?? "Display", isOn: Binding(
                        get: { !extra.excluded.contains(screen.key) }, set: { extra.use(screen.key, $0) }))
                }
                Toggle("Keep all displays at the same brightness", isOn: $extra.keepsTogether)
            }
            Picker("When Wattwind opens", selection: $extra.atLaunch) {
                ForEach(ExtraBrightnessController.AtLaunch.allCases) { Text($0.title).tag($0) }
            }
            Picker("Turn off by itself", selection: $extra.minutes) {
                Text("Never").tag(0)
                ForEach([15, 30, 60, 120, 240], id: \.self) { Text($0 < 60 ? "After \($0) minutes" : $0 == 60 ? "After an hour" : "After \($0 / 60) hours").tag($0) }
            }
            Picker("Wait when the battery is at", selection: $extra.batteryLimit) {
                Text("Never").tag(0)
                ForEach([10, 20, 30, 40, 50], id: \.self) { Text("\($0)% or less").tag($0) }
            }
            Toggle("The brightness keys go past 100%", isOn: $extra.usesKeys)
            Toggle("Show the level while using them", isOn: $extra.showsLevel).disabled(!extra.usesKeys)
            ForEach(ExtraBrightnessKeys.Use.allCases) { use in
                LabeledContent(use.title) { ShortcutField(keys: keys, use: use) }
            }
        }
    }
}

/// Shows a shortcut, and takes a new one when it is clicked.
private struct ShortcutField: View {
    @ObservedObject var keys: ExtraBrightnessKeys
    let use: ExtraBrightnessKeys.Use
    @State private var listener: Any?

    var body: some View {
        HStack(spacing: 6) {
            if keys.taken.contains(use) { Text("Used by another app").font(.caption).foregroundStyle(.red) }
            Button(listener != nil ? "Press the keys…" : keys.shortcuts[use]?.name ?? "None") { listener == nil ? listen() : stop() }
                .accessibilityLabel("Shortcut for \(use.title)")
                .accessibilityValue(keys.shortcuts[use]?.name ?? "None")
            if keys.shortcuts[use] != nil, listener == nil {
                Button { keys.set(nil, for: use) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove the shortcut")
            }
        }
        .onDisappear { stop() }
    }

    private func listen() {
        keys.pause(true)
        listener = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            // Escape leaves it as it was.
            if event.keyCode == 53, flags.isEmpty { stop(); return nil }
            guard !flags.subtracting(.shift).isEmpty, let letter = event.charactersIgnoringModifiers?.uppercased(), !letter.isEmpty else { NSSound.beep(); return nil }
            let signs: [(NSEvent.ModifierFlags, String, UInt32)] = [(.control, "⌃", 0x1000), (.option, "⌥", 0x800), (.shift, "⇧", 0x200), (.command, "⌘", 0x100)]
            let used = signs.filter { flags.contains($0.0) }
            let new = Shortcut(key: UInt32(event.keyCode), modifiers: used.reduce(0) { $0 | $1.2 }, name: used.map(\.1).joined() + (letter == " " ? "Space" : letter))
            stop()
            keys.set(new, for: use)
            return nil
        }
    }
    private func stop() {
        guard let listener else { return }
        NSEvent.removeMonitor(listener)
        self.listener = nil
        keys.pause(false)
    }
}

/// The level on the screen for a moment, as macOS shows its own.
@MainActor
final class LevelPanel {
    private var panel: NSPanel?
    private var hide: DispatchWorkItem?

    func show(_ level: Double) {
        guard let screen = NSScreen.screens.first(where: { $0.displayID.map { CGDisplayIsBuiltin($0) != 0 } == true }) ?? NSScreen.main else { return }
        let panel = panel ?? make()
        self.panel = panel
        (panel.contentView as? NSHostingView<LevelView>)?.rootView = LevelView(level: level)
        let size = NSSize(width: 250, height: 48)
        panel.setFrame(NSRect(x: screen.frame.midX - size.width / 2, y: screen.visibleFrame.maxY - size.height - 12, width: size.width, height: size.height), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        hide?.cancel()
        let work = DispatchWorkItem { [weak panel] in panel?.orderOut(nil) }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
    }

    private func make() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: LevelView(level: 100))
        return panel
    }

    private struct LevelView: View {
        let level: Double
        var body: some View {
            HStack(spacing: 10) {
                Image(systemName: "sun.max.fill")
                GeometryReader { space in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.primary.opacity(0.2))
                        Capsule().fill(.primary).frame(width: space.size.width * level / ExtraBrightness.top)
                        // Where macOS's own brightness ends.
                        Rectangle().fill(.background).frame(width: 2).offset(x: space.size.width / 2 - 1)
                    }
                }
                .frame(height: 6)
                Text("\(Int(level.rounded()))%").monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 16)
            .frame(width: 250, height: 48)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
            .accessibilityElement().accessibilityLabel("Brightness").accessibilityValue("\(Int(level.rounded())) percent")
        }
    }
}
