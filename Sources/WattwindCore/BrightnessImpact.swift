import Foundation

public struct DisplayPowerSample {
    public let timestamp: Int64
    public let brightness: Double?
    public let watts: Double?
    public let onBattery: Bool
    public let awake: Bool
    public let displayCount: Int
    public let cpuPercent: Double?
    public let uptime: Double
    public var vividRunning: Bool? = nil
    public var extendedBrightness: Double? = nil
    public var comparisonBrightness: Double? {
        // Only known non-boosted legacy samples can use the old slider value.
        extendedBrightness ?? (vividRunning == false ? brightness : nil)
    }
}

public struct BrightnessBand: Identifiable {
    public let id: Int
    public let label: String
    public var seconds: Double = 0
    public var wattSeconds: Double = 0
    public var sampleCount = 0
    public var averageWatts: Double? { seconds > 0 ? wattSeconds / seconds : nil }
    public var ready: Bool { seconds >= 300 && sampleCount >= 3 }
}

public struct BrightnessImpactSummary {
    public var bands: [BrightnessBand] = [
        .init(id: 0, label: "0–39%"), .init(id: 1, label: "40–69%"),
        .init(id: 2, label: "70–100%"), .init(id: 3, label: ">100–125%"),
        .init(id: 4, label: ">125–150%"), .init(id: 5, label: ">150%")
    ]
    public static func brightnessBand(_ value: Double) -> Int {
        value < 40 ? 0 : value < 70 ? 1 : value <= 100 ? 2 : value <= 125 ? 3 : value <= 150 ? 4 : 5
    }
    public var cpuBand: Int?
    public var displayCount: Int?
    public var observedSeconds: Double = 0
    public init() {}

    public static func cpuBand(_ percent: Double) -> Int {
        percent < 10 ? 0 : percent < 30 ? 1 : percent < 60 ? 2 : 3
    }

    public static func calculate(_ input: [DisplayPowerSample]) -> Self {
        let samples = input.sorted { $0.timestamp < $1.timestamp }
        var result = Self()
        guard let latest = samples.last, let currentCPU = latest.cpuPercent else { return result }
        result.cpuBand = cpuBand(currentCPU)
        result.displayCount = latest.displayCount
        for (last, sample) in zip(samples, samples.dropFirst()) {
            let seconds = Double(sample.timestamp - last.timestamp)
            let awakeSeconds = sample.uptime - last.uptime
            guard seconds >= 30, seconds <= 180, abs(awakeSeconds - seconds) <= 10,
                  last.awake, sample.awake, last.onBattery, sample.onBattery,
                  last.displayCount == sample.displayCount,
                  let firstBrightness = last.comparisonBrightness, let brightness = sample.comparisonBrightness,
                  brightness.isFinite, firstBrightness.isFinite, (0...800).contains(brightness), (0...800).contains(firstBrightness), abs(firstBrightness - brightness) <= 3,
                  let watts = sample.watts, let previousWatts = last.watts,
                  watts.isFinite, previousWatts.isFinite, watts > 0, previousWatts > 0,
                  let cpu = sample.cpuPercent else { continue }
            result.observedSeconds += seconds
            guard sample.displayCount == latest.displayCount, cpuBand(cpu) == result.cpuBand else { continue }
            let firstBand = brightnessBand(firstBrightness)
            let band = brightnessBand(brightness)
            guard firstBand == band else { continue }
            result.bands[band].seconds += seconds
            result.bands[band].wattSeconds += (watts + previousWatts) / 2 * seconds
            result.bands[band].sampleCount += 1
        }
        return result
    }
}
