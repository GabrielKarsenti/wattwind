import SwiftUI
import CChargeLimit

/// How full the battery may get. This is macOS's own setting, so it also holds
/// while Wattwind is closed, and System Settings shows the same number.
@MainActor
final class ChargeLimitController: ObservableObject {
    /// 80 to 100 in steps of 5. Empty if this Mac has no charge limit.
    @Published private(set) var choices: [Int] = []
    @Published private(set) var limit: Int?
    @Published private(set) var problem: String?
    /// One at a time, away from the main thread, because each call waits for macOS.
    private let queue = DispatchQueue(label: "wattwind.charge-limit", qos: .userInitiated)
    private var changes = 0

    init() { refresh() }

    var limited: Int? { limit.flatMap { $0 < 100 ? $0 : nil } }

    func refresh() {
        let before = changes
        queue.async {
            var found = [Int32](repeating: 0, count: 16)
            let count = Int(WWChargeLimitChoices(&found, 16)), now = Int(WWChargeLimitGet())
            Task { @MainActor in
                guard before == self.changes else { return }
                let choices = found.prefix(count).map(Int.init)
                if self.choices != choices { self.choices = choices }
                let limit = now > 0 ? now : nil
                if self.limit != limit { self.limit = limit }
            }
        }
    }

    func set(_ percent: Int) {
        guard choices.contains(percent), percent != limit else { return }
        changes += 1
        let change = changes
        limit = percent
        problem = nil
        queue.async {
            let kept = WWChargeLimitSet(Int32(percent))
            Task { @MainActor in
                guard change == self.changes, !kept else { return }
                self.problem = "macOS didn't accept that limit."
                self.refresh()
            }
        }
    }
}

/// The slider, with the same stops as the one in System Settings.
struct ChargeLimitSlider: View {
    @ObservedObject var controller: ChargeLimitController
    @State private var dragged: Double?

    var body: some View {
        if let first = controller.choices.first, let last = controller.choices.last, first < last, let limit = controller.limit {
            let step = Double(last - first) / Double(controller.choices.count - 1)
            VStack(alignment: .leading, spacing: 2) {
                Slider(value: Binding(get: { dragged ?? Double(limit) }, set: { new in
                    dragged = new
                    // The arrow keys and VoiceOver change it without a drag.
                    if !dragging { commit() }
                }), in: Double(first)...Double(last), step: step) { editing in
                    dragging = editing
                    if !editing { commit() }
                }
                .labelsHidden()
                .accessibilityLabel("Charge limit")
                .accessibilityValue("\(Int(dragged ?? Double(limit)))%")
                HStack(spacing: 0) {
                    ForEach(controller.choices, id: \.self) { choice in
                        if choice != first { Spacer(minLength: 0) }
                        Text("\(choice)%").monospacedDigit()
                            .fontWeight(choice == Int(dragged ?? Double(limit)) ? .semibold : .regular)
                    }
                }
                .font(.system(size: 11)).accessibilityHidden(true)
                if let problem = controller.problem { Text(problem).foregroundStyle(.red) }
            }
        }
    }

    @State private var dragging = false
    private func commit() {
        guard let new = dragged else { return }
        controller.set(Int(new.rounded()))
        dragged = nil
    }
}
