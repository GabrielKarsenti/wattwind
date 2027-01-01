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
    private static let move: Set? = handle.flatMap { dlsym($0, "DisplayServicesSetBrightnessSmooth") }
        .map { unsafeBitCast($0, to: Set.self) }

    static func read(_ id: UInt32) -> Double? {
        var value: Float = 0
        guard let get, get(id, &value) == 0, value.isFinite, value >= 0, value <= 1 else { return nil }
        return Double(value) * 100
    }

    typealias Heard = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer?, CFString?, UnsafeRawPointer?, CFDictionary?) -> Void
    typealias Watch = @convention(c) (UInt32, UInt32, Heard) -> Int32
    private static let watch: Watch? = handle.flatMap { dlsym($0, "DisplayServicesRegisterForBrightnessChangeNotifications") }
        .map { unsafeBitCast($0, to: Watch.self) }
    static let changed = Notification.Name("WattwindBrightnessChanged")
    private static var watched: Swift.Set<UInt32> = []
    /// Posts `changed` when macOS, a key or another app moves this display's brightness.
    static func follow(_ id: UInt32) {
        guard let watch, watched.insert(id).inserted else { return }
        _ = watch(id, id) { _, _, _, _, _ in
            DispatchQueue.main.async { NotificationCenter.default.post(name: BrightnessService.changed, object: nil) }
        }
    }

    /// Also while macOS is still fading to where a key sent it, when it ignores `write`. This one takes the difference.
    static func putBack(_ id: UInt32, percent: Double) -> Bool {
        guard let move, let old = read(id) else { return write(id, percent: percent) }
        return move(id, Float((percent - old) / 100)) == 0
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
    private var observers: [Any] = []
    /// The brightness macOS has for a display changed, by whatever did it.
    var onChange: ((UInt32, Double) -> Void)?
    private var last: [UInt32: Double] = [:]

    init() {
        refresh()
        for name in [BrightnessService.changed, NSApplication.didChangeScreenParametersNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.follow() }
            })
        }
        follow()
    }

    func read(_ id: UInt32) -> Double? { BrightnessService.read(id) }

    private func follow() {
        refresh()
        for display in displays {
            BrightnessService.follow(display.id)
            guard let percent = BrightnessService.read(display.id), last[display.id] != percent else { continue }
            last[display.id] = percent
            onChange?(display.id, percent)
        }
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

    func putBack(_ percent: Double, for id: UInt32) {
        guard BrightnessService.putBack(id, percent: percent), let index = displays.firstIndex(where: { $0.id == id }) else { return }
        displays[index].percent = percent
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
    let extra: ExtraBrightnessController
    let logo: LogoControl

    var body: some View {
        Card(title: "Display brightness") {
            if controller.displays.isEmpty {
                Text("No active display found.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(controller.displays) { display in
                VStack(alignment: .leading, spacing: 8) {
                    Text(display.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if let percent = display.percent {
                        DisplaySlider(display: display, percent: percent, controller: controller, extra: extra)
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
            ExtraBrightnessSwitches(controller: controller, extra: extra).font(.system(size: 13))
            LogoLightSlider(logo: logo).font(.system(size: 13)).padding(.vertical, 4)
            SettingsLink { Text("Shortcuts, displays and limits…") }.controlSize(.small)
        }
        .background(WindowVisibilityObserver { visible in
            if visible { controller.startMonitoring() } else { controller.stopMonitoring() }
        })
    }
}
