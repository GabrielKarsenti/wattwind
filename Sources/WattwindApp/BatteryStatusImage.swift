import AppKit

/// One color image keeps the percentage inside the battery in MenuBarExtra's
/// native status item, which can otherwise flatten a custom SwiftUI label.
enum BatteryStatusImage {
    @MainActor private static var last: (key: String, image: NSImage)?

    /// The same picture as last time if nothing in it changed, so macOS doesn't redraw the menu bar.
    @MainActor static func make(percent: Int?, runtime: String, connectedToPower: Bool) -> NSImage {
        let key = "\(percent ?? -1)|\(runtime)|\(connectedToPower)"
        if let last, last.key == key { return last.image }
        let image = draw(percent: percent, runtime: runtime, connectedToPower: connectedToPower)
        last = (key, image)
        return image
    }

    private static func draw(percent: Int?, runtime: String, connectedToPower: Bool) -> NSImage {
        let percentText = percent.map { "\(min(100, max(0, $0)))%" } ?? "—"
        let fill: NSColor = connectedToPower ? .systemGreen : (percent.map {
            $0 > 20 ? NSColor.white.withAlphaComponent(0.35) : $0 > 10 ? .systemYellow : .systemRed
        } ?? .clear)
        let numberAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold),
            .foregroundColor: NSColor.white
        ]
        let timeAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
            .foregroundColor: connectedToPower ? NSColor.systemGreen : NSColor.white
        ]
        let timeSize = (runtime as NSString).size(withAttributes: timeAttributes)
        // Wide enough for "100%" with room on both sides, and the same at every charge so the menu bar never shifts.
        let body = NSRect(x: 0.75, y: 3, width: ceil(("100%" as NSString).size(withAttributes: numberAttributes).width) + 6, height: 16)
        let cap = NSRect(x: body.maxX + 1.25, y: 8, width: 2.5, height: 6)
        let timeStart = cap.maxX + 8
        let width: CGFloat = runtime.isEmpty ? cap.maxX : timeStart + ceil(timeSize.width)
        let image = NSImage(size: NSSize(width: width, height: 22), flipped: false) { _ in
            let outline = NSBezierPath(roundedRect: body, xRadius: 3.5, yRadius: 3.5)
            // Leave the empty portion transparent, like the system menu-bar
            // battery. Fill only the charged fraction of the interior.
            let interior = body.insetBy(dx: 1.6, dy: 1.6)
            if let percent, percent > 0 {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: interior, xRadius: 2, yRadius: 2).addClip()
                fill.setFill()
                NSRect(x: interior.minX, y: interior.minY,
                       width: interior.width * CGFloat(min(100, max(0, percent))) / 100,
                       height: interior.height).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            NSColor.white.withAlphaComponent(0.8).setStroke()
            outline.lineWidth = 1.5
            outline.stroke()
            NSColor.white.withAlphaComponent(0.8).setFill()
            NSBezierPath(roundedRect: cap, xRadius: 1, yRadius: 1).fill()
            let numberSize = (percentText as NSString).size(withAttributes: numberAttributes)
            (percentText as NSString).draw(at: NSPoint(x: body.midX - numberSize.width / 2,
                                                      y: body.midY - numberSize.height / 2),
                                           withAttributes: numberAttributes)
            if !runtime.isEmpty {
                (runtime as NSString).draw(at: NSPoint(x: timeStart, y: (22 - timeSize.height) / 2),
                                          withAttributes: timeAttributes)
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}
