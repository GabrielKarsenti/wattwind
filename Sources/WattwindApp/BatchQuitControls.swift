import SwiftUI
import AppKit

private struct QuitTarget: Identifiable {
    let id: String
    let name: String
    let instances: [NSRunningApplication]
}

private struct QuitRequest: Identifiable {
    let id = UUID()
    let targets: [QuitTarget]
    let skippedCount: Int
}

struct BatchQuitControls: View {
    @EnvironmentObject var model: AppModel
    @State private var request: QuitRequest?
    @State private var failures: [String] = []
    @State private var showingFailures = false

    private var eligibleApps: [GroupedApp] {
        model.apps.filter { model.selectedAppIds.contains($0.id) && AppActions.canQuit($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(model.selectedAppIds.count) selected")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Force Quit Selected…", role: .destructive) { prepareConfirmation() }
                    .controlSize(.small)
                    .disabled(eligibleApps.isEmpty)
            }
            Text("Shift-click: range · ⌘-click: individual apps")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .sheet(item: $request) { request in
            VStack(alignment: .leading, spacing: 14) {
                Text("Force quit \(request.targets.count) apps?").font(.title2).bold()
                Text("Unsaved changes in these apps may be lost.")
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(request.targets) { target in
                            Text(target.name).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding(8)
                }
                .frame(maxHeight: 240)
                .background(.background.secondary)
                if request.skippedCount > 0 {
                    Text("Selected items skipped: \(request.skippedCount) (system services or no longer running).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { self.request = nil }
                        .keyboardShortcut(.cancelAction)
                    Button("Force Quit \(request.targets.count) Apps", role: .destructive) { forceQuitTargets(request) }
                }
            }
            .padding(24).frame(width: 420)
        }
        .alert("Some apps could not be force quit", isPresented: $showingFailures, presenting: failures) { _ in
            Button("OK", role: .cancel) {}
        } message: { failedNames in
            Text(failedNames.joined(separator: "\n"))
        }
    }

    private func prepareConfirmation() {
        // Snapshot exact running instances for review, rather than looking up
        // potentially different processes after the confirmation is displayed.
        let targets: [QuitTarget] = eligibleApps.compactMap { app in
            guard let bundleId = app.bundleId else { return nil }
            let instances = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
                .filter { !$0.isTerminated && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            guard !instances.isEmpty else { return nil }
            return QuitTarget(id: app.id, name: app.displayName, instances: instances)
        }
        if !targets.isEmpty {
            request = QuitRequest(targets: targets, skippedCount: model.selectedAppIds.count - targets.count)
        }
    }

    private func forceQuitTargets(_ request: QuitRequest) {
        failures = []
        for target in request.targets {
            var failed = false
            for instance in target.instances where !instance.isTerminated {
                if !instance.forceTerminate() { failed = true }
            }
            if failed { failures.append(target.name) }
        }
        self.request = nil
        showingFailures = !failures.isEmpty
        model.refreshNow()
    }
}
