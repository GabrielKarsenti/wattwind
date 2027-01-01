import SwiftUI

/// How bright the Apple logo on the lid is. Swoop has the same two controls for Noctal.
struct LogoLightSlider: View {
    @ObservedObject var logo: LogoControl
    /// Where the slider is until it is let go.
    @State private var dragged: Double?
    @State private var dragging = false

    var body: some View {
        if let percent = logo.percent {
            let shown = dragged ?? Double(percent)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "apple.logo").accessibilityHidden(true)
                    Slider(value: Binding(get: { shown }, set: { new in
                        dragged = new
                        // The arrow keys and VoiceOver change it without a drag.
                        if !dragging { keep() }
                    }), in: 0...100) { editing in
                        dragging = editing
                        if !editing { keep() }
                    }
                    .labelsHidden()
                    .accessibilityLabel("Apple logo brightness")
                    .accessibilityValue(words(shown))
                    Text(words(shown)).monospacedDigit().frame(width: 38, alignment: .trailing)
                }
                Toggle("Follow the screen and the room", isOn: Binding(get: { logo.isAutomatic }, set: { follows in
                    Task { if follows { await logo.followScreen() } else { await logo.set(percent) } }
                }))
                .toggleStyle(.checkbox)
                if let actual = logo.heldBackAt {
                    Text("It is at \(actual)% now. macOS goes the rest of the way when the light in the room changes or the screen wakes up.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let problem = logo.problem { Text(problem).foregroundStyle(.red) }
            }
            .help("The Apple logo on the lid. It stays lit with the lid closed while Noctal keeps the screen on.")
            // It may change in Swoop, or with the room, while this is open.
            .task {
                while !Task.isCancelled {
                    await logo.refresh()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
    }

    private func words(_ percent: Double) -> String { percent.rounded() == 0 ? "Off" : "\(Int(percent.rounded()))%" }
    private func keep() {
        guard let new = dragged else { return }
        Task {
            await logo.set(Int(new.rounded()))
            if !dragging { dragged = nil }
        }
    }
}
