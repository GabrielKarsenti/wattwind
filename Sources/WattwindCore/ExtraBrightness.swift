import Foundation

/// The rules for going past 100%. Nothing here touches a display.
///
/// macOS stops its own slider where a white page is as bright as it should normally be, and keeps the rest for HDR video.
/// Once something HDR is on screen, multiplying the display's color table puts everything else up there too.
public enum ExtraBrightness {
    public static let top = 200.0
    /// One press of a brightness key. macOS has 16 of them between off and 100%.
    public static let step = 6.25
    /// Below this the screen is as good as off, so there is nothing to boost.
    public static let dimmest = 20.0

    /// What macOS's own slider is set to, and what the color table is multiplied by.
    public static func split(_ percent: Double) -> (base: Double, gain: Double) {
        guard percent.isFinite else { return (100, 1) }
        let percent = min(top, max(0, percent))
        return (min(100, percent), max(1, percent / 100))
    }

    /// Past the headroom macOS gives, light colors would all turn into the same white.
    public static func gain(wanted: Double, headroom: Double) -> Double {
        guard wanted.isFinite, headroom.isFinite else { return 1 }
        return max(1, min(wanted, headroom, top / 100))
    }

    /// 100% is easy to hit with a slider that goes on past it.
    public static func snapped(_ percent: Double) -> Double { abs(percent - 100) < 2 ? 100 : percent }

    public static func stepped(_ level: Double, up: Bool, fine: Bool) -> Double {
        let size = fine ? step / 4 : step
        let steps = (level - 100) / size
        // From between two steps it goes to the next one.
        let next = up ? (steps + 0.01).rounded(.down) + 1 : (steps - 0.01).rounded(.up) - 1
        return min(top, max(100, 100 + next * size))
    }
}

/// How a display turns the colors it is given into light.
public struct LightTable: Equatable, Sendable {
    public var red: [Float], green: [Float], blue: [Float]
    public init(red: [Float], green: [Float], blue: [Float]) { self.red = red; self.green = green; self.blue = blue }

    public var white: Float { max(red.last ?? 0, green.last ?? 0, blue.last ?? 0) }
    /// Nobody has boosted or nearly blacked out this one, so it can be built on.
    public var isPlain: Bool { red.count > 1 && red.count == green.count && red.count == blue.count && white <= 1.02 && white > 0.3 }

    /// One entry more than the display has: macOS 27 cuts a table of exactly the display's size off at 1.
    public func scaled(by gain: Double) -> LightTable {
        func scale(_ channel: [Float]) -> [Float] {
            (0...channel.count).map { Self.value(channel, Double($0) / Double(channel.count)) * Float(gain) }
        }
        return LightTable(red: scale(red), green: scale(green), blue: scale(blue))
    }

    /// Looks the same. The two needn't be the same length.
    public func matches(_ other: LightTable) -> Bool {
        guard red.count > 1, other.red.count > 1 else { return false }
        return [0.25, 0.5, 0.75, 1].allSatisfy { part in
            [(red, other.red), (green, other.green), (blue, other.blue)].allSatisfy { abs(Self.value($0, part) - Self.value($1, part)) < 0.01 }
        }
    }

    private static func value(_ channel: [Float], _ part: Double) -> Float {
        let place = part * Double(channel.count - 1), low = min(channel.count - 1, Int(place)), high = min(channel.count - 1, low + 1)
        return channel[low] + (channel[high] - channel[low]) * Float(place - Double(low))
    }
}
