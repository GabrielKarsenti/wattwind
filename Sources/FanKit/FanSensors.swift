import Foundation

/// A temperature people can recognize. Several readings are averaged into one.
public struct FanSensor: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let keys: [String]

    /// Names for the M1 family. Keys that a Mac doesn't have are skipped.
    public static let known: [FanSensor] = [
        FanSensor(id: "cpu", name: "CPU average", keys: performance + efficiency),
        FanSensor(id: "cpu.performance", name: "CPU performance cores", keys: performance),
        FanSensor(id: "cpu.efficiency", name: "CPU efficiency cores", keys: efficiency),
        FanSensor(id: "gpu", name: "GPU average", keys: ["Tg05", "Tg0D", "Tg0L", "Tg0T"]),
        FanSensor(id: "memory", name: "Memory", keys: ["Tm02", "Tm06", "Tm08", "Tm09"]),
        FanSensor(id: "ssd", name: "SSD", keys: ["TH0x"]),
        FanSensor(id: "battery", name: "Battery", keys: ["TB1T", "TB2T"]),
        FanSensor(id: "air.left", name: "Air, left side", keys: ["TaLP"]),
        FanSensor(id: "air.right", name: "Air, right side", keys: ["TaRF"]),
        FanSensor(id: "wifi", name: "Wi-Fi", keys: ["TW0P"]),
    ]
    private static let performance = ["Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0b"]
    private static let efficiency = ["Tp09", "Tp0T"]

    public func celsius(_ hardware: FanHardware) -> Double? {
        let values = keys.compactMap(hardware.temperature)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }
}

public enum FanTemperature {
    public static func fahrenheit(_ celsius: Double) -> Double { celsius * 9 / 5 + 32 }
    public static func label(_ celsius: Double, fahrenheit: Bool) -> String {
        "\(Int((fahrenheit ? Self.fahrenheit(celsius) : celsius).rounded()))°\(fahrenheit ? "F" : "C")"
    }
}
