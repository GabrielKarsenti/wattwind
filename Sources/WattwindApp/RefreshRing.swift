import SwiftUI

struct RefreshRingButton: View {
    @ObservedObject var model: AppModel
    var cycleSec: TimeInterval = 15

    var body: some View {
        Button { model.refreshAll() } label: {
            Label(model.loading ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise")
                .labelStyle(.titleAndIcon)
                .frame(minWidth: 82, minHeight: 28)
        }
        .buttonStyle(.borderedProminent)
        .disabled(model.loading)
        .help("Refresh battery readings and recorded analytics (⌘R)")
        .accessibilityIdentifier("refresh-all")
    }
}
