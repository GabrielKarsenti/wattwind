import Foundation

/// The few short lines the app and the helper say to each other.
public enum FanWire {
    public static let label = "local.wattwind.fanhelper"
    public static let socketPath = "/var/run/local.wattwind.fanhelper.sock"
    public static let version = 2 // 2: finds the fan mode key under either spelling
    /// The helper gives the fans back after this many seconds without a word.
    public static let silence = 10.0
    public static let longestLine = 256

    public enum Request: Equatable, Sendable {
        case hello
        case hold([Int: Double])
        case automatic
    }

    public static func encode(_ request: Request) -> String {
        switch request {
        case .hello: return "hello\n"
        case .automatic: return "auto\n"
        case .hold(let speeds):
            return "hold " + speeds.sorted { $0.key < $1.key }.map { "\($0.key):\(Int($0.value.rounded()))" }.joined(separator: " ") + "\n"
        }
    }

    public static func decode(_ line: String) -> Request? {
        let words = line.split(separator: " ", omittingEmptySubsequences: true)
        switch words.first {
        case "hello" where words.count == 1: return .hello
        case "auto" where words.count == 1: return .automatic
        case "hold" where words.count > 1:
            var speeds: [Int: Double] = [:]
            for word in words.dropFirst() {
                let pair = word.split(separator: ":", omittingEmptySubsequences: false)
                guard pair.count == 2, let fan = Int(pair[0]), (0..<10).contains(fan),
                      let rpm = Int(pair[1]), (0...20_000).contains(rpm), speeds[fan] == nil else { return nil }
                speeds[fan] = Double(rpm)
            }
            return .hold(speeds)
        default: return nil
        }
    }
}

/// What the helper does with those lines. Kept apart from sockets so it can be checked with pretend fans.
public final class FanKeeper {
    private let hardware: FanHardware
    private var guardrail = HeatGuard()
    private var holder: Int32?
    private var lastWord = 0.0
    private var speeds: [Int: Double] = [:]
    private var held: Set<Int> = []

    public init(_ hardware: FanHardware) { self.hardware = hardware }
    public var isHolding: Bool { holder != nil }

    public func answer(_ line: String, from client: Int32, now: Double) -> String {
        guard let request = FanWire.decode(line) else { return "error unclear request" }
        switch request {
        case .hello: return "ok version \(FanWire.version)"
        case .automatic:
            if holder == client { giveBack() }
            // Nobody has them, so this also clears a speed that another app left behind.
            if holder == nil { for fan in hardware.fans() where fan.manual { _ = hardware.release(fan.id) } }
            return "ok automatic"
        case .hold(let wanted):
            guard holder == nil || holder == client else { return "error another app has the fans" }
            holder = client
            lastWord = now
            speeds = wanted
            return apply()
        }
    }

    public func left(_ client: Int32) { if holder == client { giveBack() } }

    /// Called about once a second.
    public func tick(now: Double) {
        guard holder != nil else { return }
        if now - lastWord > FanWire.silence { giveBack() } else { _ = apply() }
    }

    public func giveBack() {
        for id in held where !hardware.release(id) { _ = hardware.release(id) }
        held = []; speeds = [:]; holder = nil
        guardrail = HeatGuard()
    }

    private func apply() -> String {
        let hot = guardrail.update(cpu: FanSensor.known[0].celsius(hardware))
        let fans = hardware.fans()
        for id in held where speeds[id] == nil { if hardware.release(id) { held.remove(id) } }
        for (id, rpm) in speeds {
            guard let fan = fans.first(where: { $0.id == id }), fan.controllable else { giveBack(); return "error no such fan" }
            held.insert(id)
            guard hardware.hold(fan, rpm: hot ? fan.maximum : min(fan.maximum, max(fan.minimum, rpm))) else {
                giveBack()
                return "error this Mac refused the speed"
            }
        }
        return hot ? "ok hot" : "ok holding"
    }
}
