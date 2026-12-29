import Foundation

extension Reporter {
    public func batteryUsage(range: DateRange) throws -> BatteryUsageEstimate {
        let from = "COALESCE((SELECT MAX(timestamp) FROM samples WHERE timestamp < ?), ?)"
        let measured = "timestamp >= \(from) AND timestamp <= ? AND battery_percent BETWEEN 0 AND 100"
        func prepare(_ query: String) throws -> Statement {
            let statement = try dbForBatteryUsage.prepare(query)
            try statement.bind(1, range.from)
            try statement.bind(2, range.from)
            try statement.bind(3, range.to)
            return statement
        }
        var frames: [BatteryUsageFrame] = []
        let times = try prepare("""
        SELECT timestamp, MAX(battery_percent), MIN(is_on_battery)
        FROM samples WHERE \(measured) GROUP BY timestamp ORDER BY timestamp;
        """)
        defer { times.finalize() }
        while times.step() {
            frames.append(.init(timestamp: times.int64(0), percent: times.int(1), onBattery: times.int(2) == 1, energy: [:]))
        }
        // Most apps used nothing in most minutes. Leaving those rows out makes a week several times quicker.
        let used = try prepare("""
        SELECT timestamp, COALESCE(bundle_id, exec_path, 'unknown'), SUM(energy_billed_raw)
        FROM samples WHERE \(measured) AND energy_billed_raw > 0
        GROUP BY timestamp, COALESCE(bundle_id, exec_path, 'unknown') ORDER BY timestamp;
        """)
        defer { used.finalize() }
        var index = 0
        while used.step() {
            let timestamp = used.int64(0)
            while index < frames.count, frames[index].timestamp < timestamp { index += 1 }
            // A minute recorded between the two queries waits for the next refresh.
            guard index < frames.count, frames[index].timestamp == timestamp else { continue }
            frames[index].energy[used.string(1) ?? "unknown"] = used.double(2)
        }
        return .calculate(frames, since: range.from)
    }
}
