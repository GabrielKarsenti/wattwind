import SwiftUI
import FanKit

/// The fans in the menu bar dropdown. Every choice is made here, so there is no
/// window to open.
struct FanSection: View {
    @ObservedObject var fans: FanController
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Fans").font(.system(size: 13, weight: .semibold))
                Spacer()
                if fans.canChange { saved }
            }
            if together {
                ForEach(fans.fans) { FanSpeed(fan: $0, fans: fans) }
                if fans.canChange { FanControls(fans: fans, fan: nil) }
            } else {
                ForEach(fans.fans) { fan in
                    FanSpeed(fan: fan, fans: fans)
                    if fans.canChange { FanControls(fans: fans, fan: fan).padding(.bottom, 4) }
                }
            }
            if naming { nameField }
            if fans.canChange && fans.fans.count > 1 {
                Toggle("Same for both fans", isOn: Binding(get: { together }, set: fans.setTogether))
                    .toggleStyle(.checkbox)
            }
            if showsStatus { Text(fans.status).fixedSize(horizontal: false, vertical: true) }
            if let problem = fans.problem {
                Text(problem).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if !fans.canChange { setup }
        }
        .font(.system(size: 12))
        .controlSize(.small)
    }

    private var together: Bool { fans.runsTogether }
    private var showsStatus: Bool { fans.otherAppRunning || fans.hot || fans.setElsewhere || (fans.wantsControl && !fans.canChange) }

    private var saved: some View {
        Menu(fans.presets.first { $0.name == fans.presetName }?.name ?? "Saved settings") {
            ForEach(fans.presets) { preset in Button(preset.name) { fans.apply(preset) } }
            if !fans.presets.isEmpty { Divider() }
            Button("Save These Settings") { newName = ""; naming = true }.disabled(!fans.wantsControl)
            if !fans.presets.isEmpty {
                Menu("Delete") {
                    ForEach(fans.presets) { preset in Button(preset.name) { fans.delete(preset) } }
                }
            }
        }
        .fixedSize()
    }

    private var nameField: some View {
        HStack {
            TextField("Name these settings", text: $newName).textFieldStyle(.roundedBorder).onSubmit(save)
            Button("Save", action: save).disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel") { naming = false }
        }
    }
    private func save() { fans.savePreset(named: newName); naming = false }

    @ViewBuilder private var setup: some View {
        if fans.otherAppRunning {
            Button("Quit Macs Fan Control") { fans.quitOtherApp() }
        } else if fans.helper != .unknown && fans.helper != .ready {
            Text(setupMessage).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(fans.helper == .missing ? "Turn On Fan Control" : "Set Up Again") { fans.turnOn() }.disabled(fans.working)
                if fans.working { ProgressView() }
            }
        }
    }
    private var setupMessage: String {
        switch fans.helper {
        case .outdated: return "The fan helper is from another version of Wattwind."
        case .silent: return "The fan helper isn't answering. Check that it's allowed in System Settings, under General, Login Items & Extensions."
        default: return "To change speeds, macOS asks for your password once."
        }
    }
}

/// One fan's speed as a share of its own range.
private struct FanSpeed: View {
    let fan: FanReading
    @ObservedObject var fans: FanController
    var body: some View {
        HStack(spacing: 10) {
            Text(fans.name(of: fan)).frame(width: 60, alignment: .leading)
            ProgressView(value: min(1, max(0, fan.rpm / max(1, fan.maximum)))).progressViewStyle(.linear)
            Text("\(Int(fan.rpm.rounded()).formatted()) rpm").monospacedDigit().frame(width: 66, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

/// How one fan runs, or every fan when none is given.
private struct FanControls: View {
    @ObservedObject var fans: FanController
    let fan: FanReading?

    private enum Kind: String, CaseIterable, Identifiable {
        case automatic = "Auto", fullSpeed = "Full", fixed = "Set speed", temperature = "By temp"
        var id: String { rawValue }
    }
    private var mode: FanMode { fans.mode(of: fan?.id ?? fans.fans.first?.id ?? 0) }
    private var kind: Kind {
        switch mode {
        case .automatic: return .automatic
        case .fullSpeed: return .fullSpeed
        case .fixed: return .fixed
        case .temperature: return .temperature
        }
    }
    private var slowest: Double { fan?.minimum ?? fans.fans.map(\.minimum).min() ?? 0 }
    private var fastest: Double { max(slowest + 1, fan?.maximum ?? fans.fans.map(\.maximum).max() ?? 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Mode", selection: Binding(get: { kind }, set: choose)) {
                ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .accessibilityLabel(fan.map { "\(fans.name(of: $0)) mode" } ?? "Fan mode")

            switch mode {
            case .fixed(let rpm):
                FanSlider(title: "Speed", value: rpm, range: slowest...fastest, step: 50,
                          text: { "\(Int($0.rounded()).formatted()) rpm" }) { set(.fixed(rpm: $0)) }
            case .temperature(let sensor, let start, let full):
                Picker("Follow", selection: Binding(get: { sensor }, set: { set(.temperature(sensor: $0, start: start, full: full)) })) {
                    ForEach(fans.sensors) { Text($0.name).tag($0.id) }
                }
                FanSlider(title: "Speed up at", value: start, range: 30...90, step: 1, text: fans.label) {
                    set(.temperature(sensor: sensor, start: $0, full: max(full, $0 + 5)))
                }
                FanSlider(title: "Full at", value: full, range: 35...95, step: 1, text: fans.label) {
                    set(.temperature(sensor: sensor, start: min(start, $0 - 5), full: $0))
                }
            case .automatic, .fullSpeed: EmptyView()
            }
        }
    }

    private func set(_ mode: FanMode) {
        if let fan { fans.set(mode, for: fan.id) } else { fans.setAll(mode) }
    }
    private func choose(_ kind: Kind) {
        guard kind != self.kind else { return }
        switch kind {
        case .automatic: set(.automatic)
        case .fullSpeed: set(.fullSpeed)
        case .fixed: set(.fixed(rpm: ((slowest + fastest) / 2 / 50).rounded() * 50))
        case .temperature: set(.temperature(sensor: "cpu", start: 50, full: 85))
        }
    }
}

/// Shows the number while dragging and only sets the fan when the drag ends.
private struct FanSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let text: (Double) -> String
    let commit: (Double) -> Void
    @State private var dragged: Double?

    var body: some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 70, alignment: .leading)
            Slider(value: Binding(get: { min(range.upperBound, max(range.lowerBound, dragged ?? value)) },
                                  set: { dragged = min(range.upperBound, ($0 / step).rounded() * step) }), in: range) { editing in
                if !editing, let new = dragged { commit(new); dragged = nil }
            }
            .labelsHidden()
            .accessibilityLabel(title).accessibilityValue(text(dragged ?? value))
            Text(text(dragged ?? value)).monospacedDigit().frame(width: 66, alignment: .trailing)
        }
    }
}

struct TemperatureList: View {
    @ObservedObject var fans: FanController
    var body: some View {
        VStack(spacing: 6) {
            ForEach(fans.sensors) { sensor in
                HStack {
                    Text(sensor.name)
                    Spacer()
                    Text(fans.label(sensor.celsius)).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
