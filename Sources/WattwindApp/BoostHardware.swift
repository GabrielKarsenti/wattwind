import AppKit
import IOKit
import Metal
import QuartzCore
import WattwindCore

/// The Mac's own displays, for ExtraBrightnessController.
@MainActor
final class BoostHardware: BoostScreens {
    private let brightness: DisplayBrightnessController
    private let device = MTLCreateSystemDefaultDevice()
    private lazy var queue = device?.makeCommandQueue()
    private var lights: [UInt32: Light] = [:]

    init(brightness: DisplayBrightnessController) { self.brightness = brightness }

    private func screen(_ id: UInt32) -> NSScreen? { NSScreen.screens.first { $0.displayID == id } }

    func list() -> [BoostScreen] {
        let closed = Self.lidIsClosed
        return NSScreen.screens.compactMap { screen in
            guard let id = screen.displayID else { return nil }
            let builtIn = CGDisplayIsBuiltin(id) != 0
            return BoostScreen(id: id, key: Self.key(id), builtIn: builtIn, inUse: screen == NSScreen.main,
                               potential: screen.maximumPotentialExtendedDynamicRangeColorComponentValue,
                               lit: CGDisplayIsAsleep(id) == 0 && !(builtIn && closed), base: brightness.read(id))
        }
    }

    func headroom(_ id: UInt32) -> Double { screen(id).map { Double($0.maximumExtendedDynamicRangeColorComponentValue) } ?? 1 }

    func table(_ id: UInt32) -> LightTable? {
        let size = CGDisplayGammaTableCapacity(id)
        guard size > 1, size <= 16384 else { return nil }
        var red = [Float](repeating: 0, count: Int(size)), green = red, blue = red, count: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, size, &red, &green, &blue, &count) == .success, count > 1, count <= size else { return nil }
        return LightTable(red: Array(red.prefix(Int(count))), green: Array(green.prefix(Int(count))), blue: Array(blue.prefix(Int(count))))
    }

    /// macOS takes the table back by itself when this app ends, however it ends.
    func write(_ table: LightTable, to id: UInt32) -> Bool {
        CGSetDisplayTransferByTable(id, UInt32(table.red.count), table.red, table.green, table.blue) == .success
    }

    func light(_ id: UInt32, _ on: Bool) {
        guard on, let screen = screen(id) else { lights.removeValue(forKey: id)?.close(); return }
        if let light = lights[id] {
            light.follow(screen)
            // It may have been thrown away while the screen was asleep.
            if screen.maximumExtendedDynamicRangeColorComponentValue < 1.05 { light.draw() }
            return
        }
        guard let device, let queue, let light = Light(device: device, queue: queue, screen: screen) else { return }
        lights[id] = light
    }

    func setBase(_ percent: Double, for id: UInt32) { brightness.setBrightness(percent, for: id) }
    func putBack(_ percent: Double, for id: UInt32) { brightness.putBack(percent, for: id) }
    var vividIsOpen: Bool { DisplayPowerReader.isVividRunning }
    var isHot: Bool { [.serious, .critical].contains(ProcessInfo.processInfo.thermalState) }

    private static func key(_ id: UInt32) -> String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return "display-\(id)" }
        return CFUUIDCreateString(nil, uuid) as String
    }

    private static var lidIsClosed: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool ?? false
    }

    /// One point of HDR in the corner of the screen, where the MacBook's own corner is rounded off.
    private final class Light {
        /// A panel that doesn't activate the app. macOS keeps an ordinary window out of another app's full screen, and without it there is no extra light.
        private let window: NSPanel
        private let layer = CAMetalLayer()
        private let queue: MTLCommandQueue

        init?(device: MTLDevice, queue: MTLCommandQueue, screen: NSScreen) {
            self.queue = queue
            layer.device = device
            layer.pixelFormat = .rgba16Float
            layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            layer.wantsExtendedDynamicRangeContent = true
            layer.drawableSize = CGSize(width: 2, height: 2)
            window = NSPanel(contentRect: Self.place(screen), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            window.setAccessibilityElement(false)
            let view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
            view.layer = layer
            view.wantsLayer = true
            window.contentView = view
            window.orderFrontRegardless()
            draw()
        }

        private static func place(_ screen: NSScreen) -> NSRect { NSRect(x: screen.frame.minX, y: screen.frame.maxY - 1, width: 1, height: 1) }
        func follow(_ screen: NSScreen) {
            let place = Self.place(screen)
            if window.frame != place { window.setFrame(place, display: true); draw() }
        }
        func draw() {
            guard let drawable = layer.nextDrawable(), let buffer = queue.makeCommandBuffer() else { return }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 4, green: 4, blue: 4, alpha: 1)
            buffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
            buffer.present(drawable)
            buffer.commit()
        }
        func close() { window.close() }
    }
}

extension NSScreen {
    var displayID: UInt32? { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
}
