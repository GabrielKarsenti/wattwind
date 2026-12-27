import SwiftUI
import AppKit
import CoreGraphics
import Darwin
import WattwindCore

// Loaded dynamically so an unavailable system interface leaves the rest of
// the battery app usable. Unsupported monitors are never software-dimmed.
private enum BrightnessService {
    typealias Get = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    typealias Set = @convention(c) (UInt32, Float) -> Int32
    static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    static let get: Get? = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }
        .map { unsafeBitCast($0, to: Get.self) }
    static let set: Set? = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }
        .map { unsafeBitCast($0, to: Set.self) }

    static func read(_ id: UInt32) -> Double? {
        var value: Float = 0
        guard let get, get(id, &value) == 0, value.isFinite, value >= 0, value <= 1 else { return nil }
        return Double(value) * 100
    }

    static func write(_ id: UInt32, percent: Double) -> Bool {
        guard percent.isFinite, let set else { return false }
        return set(id, Float(min(100, max(0, percent)) / 100)) == 0
    }
}

struct BrightnessDisplay: Identifiable {
    let id: UInt32
    let name: String
    let builtIn: Bool
    var percent: Double?
}

@MainActor
final class DisplayBrightnessController: ObservableObject {
    @Published private(set) var displays: [BrightnessDisplay] = []
    @Published private(set) var vividRunning = false
    @Published private(set) var extendedLevel: Double?
    @Published private(set) var error: String?
    private var timer: Timer?
    private var editing = false
    private var monitoringRequested = false

    init() {
        refresh()
    }

    func startMonitoring() {
        monitoringRequested = true
        refresh()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        timer?.tolerance = 1
    }

    func stopMonitoring() { monitoringRequested = false; pauseMonitoring() }
    func pauseMonitoring() { timer?.invalidate(); timer = nil }
    func resumeMonitoringIfNeeded() { if monitoringRequested { startMonitoring() } }

    var primary: BrightnessDisplay? { displays.first(where: { $0.builtIn }) ?? displays.first }

    func refresh() {
        vividRunning = DisplayPowerReader.isVividRunning
        guard !editing else { return }
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else {
            error = "Could not read connected displays."
            return
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return }
        let screens = NSScreen.screens
        displays = ids.prefix(Int(count)).map { id in
            let screen = screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
            }
            let builtIn = CGDisplayIsBuiltin(id) != 0
            return BrightnessDisplay(id: id, name: screen?.localizedName ?? (builtIn ? "Built-in display" : "Display \(id)"),
                                     builtIn: builtIn, percent: BrightnessService.read(id))
        }.sorted { ($0.builtIn ? 0 : 1, $0.id) < ($1.builtIn ? 0 : 1, $1.id) }
        if let builtIn = displays.first(where: { $0.builtIn }) {
            extendedLevel = DisplayPowerReader.extendedLevel(basePercent: builtIn.percent, displayID: builtIn.id)
        } else { extendedLevel = nil }
    }

    func setEditing(_ value: Bool) {
        editing = value
        if !value { refresh() }
    }

    func setBrightness(_ percent: Double, for id: UInt32) {
        guard let index = displays.firstIndex(where: { $0.id == id }), displays[index].percent != nil else { return }
        guard BrightnessService.write(id, percent: percent) else {
            error = "This display did not accept the brightness change."
            return
        }
        displays[index].percent = min(100, max(0, percent))
        error = nil
    }
}

struct DisplayBrightnessCard: View {
    @ObservedObject var controller: DisplayBrightnessController

    var body: some View {
        Card(title: "Display brightness") {
            if controller.displays.isEmpty {
                Text("No active display found.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(controller.displays) { display in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(display.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Spacer()
                        Text(display.percent.map { "\(Int($0.rounded()))%" } ?? "Unavailable")
                            .font(.system(size: 13)).monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    if let percent = display.percent {
                        Slider(value: Binding(get: {
                            controller.displays.first(where: { $0.id == display.id })?.percent ?? percent
                        }, set: {
                            controller.setBrightness($0, for: display.id)
                        }), in: 0...100, label: {
                            Text("\(display.name) brightness")
                        }, minimumValueLabel: {
                            Image(systemName: "sun.min").foregroundStyle(.secondary)
                        }, maximumValueLabel: {
                            Image(systemName: "sun.max.fill").foregroundStyle(.secondary)
                        }, onEditingChanged: controller.setEditing)
                        .labelsHidden()
                        .accessibilityLabel("\(display.name) brightness")
                        .accessibilityValue("\(Int(percent.rounded())) percent")
                        .accessibilityIdentifier("display-brightness-\(display.id)")
                    } else {
                        Text("Brightness control is not available for this display.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            if let error = controller.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            if controller.vividRunning {
                Text("Vivid is running. This slider changes macOS brightness; Vivid controls its extra brightness separately.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Lower brightness can help extend battery life.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .background(WindowVisibilityObserver { visible in
            if visible { controller.startMonitoring() } else { controller.stopMonitoring() }
        })
    }
}
