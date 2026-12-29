import SwiftUI
import AppKit
import WattwindCore

extension AppModel {
    var runtimeMinutes: Int? {
        guard let battery = batterySnapshot, !battery.externalConnected else { return nil }
        if let minutes = battery.macOsTimeRemainingMin { return minutes }
        guard battery.remainingWh > 0,
              let power = avgWatts1h ?? liveWatts?.watts,
              power > 0.5 else { return nil }
        return max(1, Int(battery.remainingWh / power * 60))
    }

    var menuBarConnectedToPower: Bool {
        batterySnapshot.map { $0.externalConnected || $0.isCharging } ?? false
    }

    var menuBarRuntimeText: String {
        guard let battery = batterySnapshot else { return "…" }
        if menuBarConnectedToPower {
            // Nothing left to wait for. A narrower icon is also hidden less often when the menu bar is full.
            if battery.percent >= 100 { return "" }
            if let minutes = battery.macOsTimeToFullChargeMin { return runtimeLabel(minutes) }
            return battery.isCharging ? "…" : "Paused"
        }
        return runtimeMinutes.map(runtimeLabel) ?? "…"
    }

    var menuBarTitle: String {
        guard let battery = batterySnapshot else { return "Reading battery" }
        if menuBarConnectedToPower {
            if battery.percent >= 100 { return "\(battery.percent)% fully charged" }
            if !battery.isCharging && battery.macOsTimeToFullChargeMin == nil {
                return "\(battery.percent)% connected to power; charging paused"
            }
            return "\(battery.percent)% \(menuBarRuntimeText) until fully charged"
        }
        return "\(battery.percent)% \(menuBarRuntimeText) until empty"
    }

    func runtimeLabel(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h \(minutes % 60)m"
    }
}

/// The panel under the battery in the menu bar. A plain menu dims every line
/// that isn't a button, which made the battery details the hardest part to read.
/// Everything opens inside it. Only "Open Wattwind" shows a window.
struct BatteryMenuView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var fans: FanController
    @ObservedObject var charge: ChargeLimitController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    /// One part open at a time keeps the panel on the screen.
    enum Part { case battery, charge, activity, fans, temperatures, options }
    @State var open: Part?
    @State private var openApp: String?
    @State private var height: CGFloat = 560

    var body: some View {
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 320, height: min(height, (NSScreen.main?.visibleFrame.height ?? 800) - 16))
        .background(WindowVisibilityObserver { visible in
            fans.watch("panel", visible)
            model.panelVisible = visible
            guard visible else { return }
            model.refreshLiveWatts()
            model.displayBrightness.refresh()
            charge.refresh()
            if Date().timeIntervalSince(model.lastRefresh) >= 60 || model.apps.isEmpty || model.appsRange != model.range { model.refreshNow() }
        })
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            battery.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
            if let snapshot = model.batterySnapshot {
                PanelPart(title: "Battery details", isOpen: binding(.battery)) {
                    BatteryDetailRows(snapshot: snapshot, size: 12, spacing: 3, temperature: fans.label)
                }
            }
            if let limit = charge.limit, charge.choices.count > 1 {
                PanelPart(title: "Charge limit", detail: "\(limit)%", isOpen: binding(.charge)) { ChargeLimitSlider(controller: charge) }
            }
            if model.activity.now != nil {
                PanelPart(title: "Activity", detail: activityLine, isOpen: binding(.activity)) {
                    ActivityRows(snapshot: model.activity, temperature: fans.label)
                }
            }
            Divider().padding(.top, 6)
            if fans.available {
                FanSection(fans: fans).padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 6)
                if let lately = model.activity.fansLately {
                    PanelPart(title: "Fan analytics", detail: FanText.shareOnly(lately), isOpen: binding(.fans)) {
                        FanLately(history: lately, points: model.activity.fanLine, top: fans.fans.map(\.maximum).max() ?? 6000)
                    }
                }
            }
            if !fans.sensors.isEmpty {
                PanelPart(title: "Temperatures", detail: temperatureLine, isOpen: binding(.temperatures)) { TemperatureList(fans: fans) }
                Divider().padding(.top, 6)
            }
            apps.padding(.vertical, 8)
            Divider()
            PanelBrightness(controller: model.displayBrightness, saver: model.batterySaver)
                .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            PanelPart(title: "Options", isOpen: binding(.options)) { options }.padding(.top, 6)
            actions.padding(.bottom, 6)
        }
    }

    private func binding(_ part: Part) -> Binding<Bool> {
        Binding(get: { open == part }, set: { open = $0 ? part : nil })
    }

    @ViewBuilder private var battery: some View {
        if let battery = model.batterySnapshot {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(battery.percent)%").font(.system(size: 28, weight: .semibold)).monospacedDigit()
                    Spacer()
                    Text(remaining(battery)).font(.system(size: 13)).multilineTextAlignment(.trailing)
                }
                HStack(spacing: 0) {
                    PanelFigure(title: battery.isCharging ? "Charging at" : "Using",
                                value: model.liveWatts.map { String(format: "%.1f W", $0.watts) } ?? "…")
                    PanelFigure(title: "Health", value: "\(battery.healthPercent)%")
                    PanelFigure(title: "Cycles", value: "\(battery.cycleCount)")
                }
            }
        } else {
            Text("Reading battery…")
        }
    }

    private func remaining(_ battery: BatterySnapshot) -> String {
        if battery.isCharging {
            return battery.macOsTimeToFullChargeMin.map { "\(charge.limited.map { "\($0)%" } ?? "Full") in about \(model.runtimeLabel($0))" } ?? "Charging"
        }
        if battery.externalConnected, let limit = charge.limited, battery.percent >= limit { return "Charged to your \(limit)% limit" }
        if battery.externalConnected { return battery.percent >= 100 ? "Fully charged" : "Plugged in, charging paused" }
        return model.runtimeMinutes.map { "About \(model.runtimeLabel($0)) left" } ?? "Working out time left…"
    }

    private var temperatureLine: String? {
        let parts = [("cpu", "CPU"), ("gpu", "GPU")].compactMap { id, name in
            fans.sensors.first { $0.id == id }.map { "\(name) \(fans.label($0.celsius))" }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "  ")
    }

    private var activityLine: String? {
        model.activity.now.map { $0.isOld ? "No reading since \(ActivityText.time($0.date))" : "\($0.level.word)  CPU \(ActivityText.percent($0[.cpu] ?? 0))" }
    }

    /// The list still shows the time range chosen before.
    private var waiting: Bool { !model.apps.isEmpty && model.appsRange != model.range }

    private var apps: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Battery use by app").font(.system(size: 13, weight: .semibold))
                Spacer()
                if waiting { ProgressView().controlSize(.mini) }
                // A menu is as wide as its own words. A pop-up button is as wide as its longest choice.
                Menu(model.range.displayName) {
                    Picker("Time", selection: $model.range) {
                        ForEach(TimeRange.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
                .controlSize(.small).fixedSize()
                .accessibilityLabel("Time").accessibilityValue(Text(model.range.displayName))
            }
            .padding(.horizontal, 16).padding(.vertical, 4)
            if model.apps.isEmpty {
                Text(model.hasLoaded ? "No app used the battery in this time." : "Loading…").font(.system(size: 12)).padding(.horizontal, 16).padding(.vertical, 4)
            }
            ForEach(Array(model.apps.filter { !$0.isSystem }.prefix(5))) { app in
                PanelRow { openApp = openApp == app.id ? nil : app.id } label: {
                    Image(nsImage: IconCache.shared.icon(forAppPath: app.parentAppPath))
                        .resizable().frame(width: 18, height: 18)
                    Text(app.displayName).lineLimit(1)
                    Spacer()
                    Text(waiting ? "…" : model.batteryUsedLabel(of: app).replacingOccurrences(of: " used", with: "")).monospacedDigit()
                }
                if openApp == app.id {
                    HStack {
                        if AppActions.canQuit(app) {
                            Button("Quit \(app.displayName)") { AppActions.quit(app: app, force: false); openApp = nil }
                        } else {
                            Text("Not running").font(.system(size: 12))
                        }
                    }
                    .controlSize(.small).padding(.leading, 42).padding(.vertical, 4)
                }
            }
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            if fans.available {
                Picker("In the menu bar", selection: $fans.menuBar) {
                    ForEach(FanMenuBarReading.allCases) { Text($0.title).tag($0) }
                }
                Picker("Temperatures in", selection: $fans.fahrenheit) {
                    Text("Fahrenheit").tag(true)
                    Text("Celsius").tag(false)
                }
            }
            if fans.helper == .ready {
                Button("Turn Off Fan Control") { fans.turnOff() }.disabled(fans.working)
                Text("macOS runs the fans again, and asks for your password to remove the helper.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .controlSize(.small)
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelRow {
                dismiss()
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            } label: { Text("Open Wattwind"); Spacer() }
            PanelRow { model.refreshLiveWatts(); model.displayBrightness.refresh(); model.refreshNow(); model.refreshActivity(); fans.refresh() } label: { Text("Refresh"); Spacer() }
            PanelRow { NSApp.terminate(nil) } label: { Text("Quit Wattwind"); Spacer() }
        }
    }
}

/// A line that opens its details below itself.
private struct PanelPart<Content: View>: View {
    let title: String
    var detail: String? = nil
    @Binding var isOpen: Bool
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelRow { isOpen.toggle() } label: {
                Text(title)
                Spacer()
                if let detail, !isOpen { Text(detail).font(.system(size: 12)).monospacedDigit() }
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0)).accessibilityHidden(true)
            }
            .accessibilityValue(isOpen ? "Open" : "Closed")
            if isOpen { content().font(.system(size: 12)).padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8) }
        }
    }
}

private struct PanelFigure: View {
    let title: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 13, weight: .medium)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Lights up under the pointer, like a line in a menu.
private struct PanelRow<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) { label() }
                .font(.system(size: 13))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hovering ? 0.12 : 0)))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .onHover { hovering = $0 }
    }
}

private struct PanelBrightness: View {
    @ObservedObject var controller: DisplayBrightnessController
    @ObservedObject var saver: BatterySaverController
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(controller.displays) { display in
                if controller.displays.count > 1 { Text(display.name).lineLimit(1) }
                if let percent = display.percent {
                    HStack(spacing: 8) {
                        Image(systemName: "sun.max").accessibilityHidden(true)
                        Slider(value: Binding(get: { controller.displays.first { $0.id == display.id }?.percent ?? percent },
                                              set: { controller.setBrightness($0, for: display.id) }),
                               in: 0...100, onEditingChanged: controller.setEditing)
                            .accessibilityLabel("\(display.name) brightness")
                        Text("\(Int(percent.rounded()))%").monospacedDigit().frame(width: 38, alignment: .trailing)
                    }
                } else {
                    Text("Its brightness can't be changed from here.")
                }
            }
            if let error = controller.error { Text(error).foregroundStyle(.red) }
            Toggle("Dim the display on battery", isOn: $saver.enabled).font(.system(size: 13)).toggleStyle(.checkbox)
        }
        .font(.system(size: 12))
    }
}

/// Watches the fans too, so their reading in the menu bar stays current.
struct BatteryMenuLabel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var fans: FanController
    var body: some View {
        Image(nsImage: BatteryStatusImage.make(percent: model.batterySnapshot?.percent,
                                               runtime: [model.menuBarRuntimeText, fans.menuBarText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  "),
                                               connectedToPower: model.menuBarConnectedToPower))
            .accessibilityLabel([model.menuBarTitle, fans.menuBarText].compactMap { $0 }.joined(separator: ", "))
    }
}
