import Foundation

extension Reporter {
    public func brightnessImpact(range: DateRange) throws -> BrightnessImpactSummary {
        let statement = try dbForBatteryUsage.prepare("""
            SELECT timestamp, brightness_percent, battery_watts, on_battery,
                   display_awake, display_count, cpu_percent, uptime_seconds, vivid_running, extended_brightness_percent
            FROM display_power_samples WHERE timestamp BETWEEN ? AND ? ORDER BY timestamp;
            """)
        defer { statement.finalize() }
        try statement.bind(1, range.from)
        try statement.bind(2, range.to)
        var samples: [DisplayPowerSample] = []
        while statement.step() {
            samples.append(.init(timestamp: statement.int64(0),
                                 brightness: statement.isNull(1) ? nil : statement.double(1),
                                 watts: statement.isNull(2) ? nil : statement.double(2),
                                 onBattery: statement.int(3) == 1, awake: statement.int(4) == 1,
                                 displayCount: statement.int(5),
                                 cpuPercent: statement.isNull(6) ? nil : statement.double(6),
                                 uptime: statement.double(7),
                                 vividRunning: statement.isNull(8) ? nil : statement.int(8) == 1,
                                 extendedBrightness: statement.isNull(9) ? nil : statement.double(9)))
        }
        return .calculate(samples)
    }
}
