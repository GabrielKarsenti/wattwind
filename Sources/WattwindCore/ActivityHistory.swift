import Foundation

/// Reads what the collector wrote about the whole Mac. Nothing is measured here.

/// A number the collector keeps for every minute. The raw value is its column.
public enum ActivityMetric: String, CaseIterable, Sendable {
    case load1, load5, load15, cpu, gpu, watts, heat, swap = "swap_mb", processes
    case fastCores = "fast_cores", efficiencyCores = "efficiency_cores"
    case gpuMemory = "gpu_memory_mb", gpuWatts = "gpu_watts"
    case memoryFree = "memory_free", appMemory = "app_memory_mb", systemMemory = "wired_mb"
    case compressed = "compressed_mb", cached = "cached_mb", swapIn = "swap_in", swapOut = "swap_out"
    case cpuTemperature = "cpu_temp", cpuHottest = "cpu_hottest", gpuTemperature = "gpu_temp"
    case ssdTemperature = "ssd_temp", batteryTemperature = "battery_temp", fans = "fan_rpm"
    case firstFan = "fan1_rpm", secondFan = "fan2_rpm", fansSet = "fans_set"
    case networkIn = "net_in", networkOut = "net_out", diskRead = "disk_read", diskWrite = "disk_write"
    case diskFree = "disk_free_gb", battery = "battery_percent", pluggedIn = "plugged_in"
    case claudeSessions = "claude_sessions", simulators

    static let charted: [ActivityMetric] = [.load1, .cpu, .gpu, .memoryFree, .swap, .cpuHottest, .gpuTemperature, .fans, .firstFan, .secondFan,
                                            .watts, .networkIn, .networkOut, .diskRead, .diskWrite]
}

/// What an app can use the most of.
public enum ActivityKind: String, CaseIterable, Identifiable, Sendable {
    case cpu = "top_cpu", memory = "top_memory", gpu = "top_gpu", power = "top_power", disk = "top_disk", network = "top_network"
    public var id: String { rawValue }
}

public enum ActivityLevel: Int, Sendable {
    case normal, busy, overloaded

    /// A short spike passes, so the lower of the 1 and 5 minute loads counts.
    public static func of(load1: Double, load5: Double, memoryFree: Double, cores: Int) -> ActivityLevel {
        let load = min(load1, load5), cores = Double(cores)
        if load >= 5 * cores || memoryFree <= 15 { return .overloaded }
        return load >= 2 * cores || memoryFree <= 30 ? .busy : .normal
    }
}

public struct ActivityUse: Identifiable, Equatable, Sendable {
    public let name: String
    public let value: Double
    public var id: String { name }
}

public struct ActivityNow: Sendable {
    public let date: Date
    public let level: ActivityLevel
    public let builds: Int
    public let top: [ActivityKind: [ActivityUse]]
    let values: [ActivityMetric: Double]
    public subscript(_ metric: ActivityMetric) -> Double? { values[metric] }

    public var buildNames: [String] {
        ["Xcode build", "Swift build", "tests", "video export", "compiling"].enumerated()
            .compactMap { builds & (1 << $0.offset) == 0 ? nil : $0.element }
    }
}

public struct ActivityPoint: Sendable {
    public let date: Date
    let values: [ActivityMetric: Double]
    public subscript(_ metric: ActivityMetric) -> Double? { values[metric] }
}

/// A stretch of time the Mac was overloaded.
public struct ActivitySpell: Identifiable, Sendable {
    public let start: Date
    public let end: Date
    public let peakLoad: Double
    public let lowestMemoryFree: Int
    public var topCPU: ActivityUse?
    public var topMemory: ActivityUse?
    public var id: Date { start }
}

public struct ActivityOverload: Sendable {
    public var minutes = 0
    public var spells: [ActivitySpell] = []
    public init() {}
}

public struct ActivityHistory {
    let db: Database
    let cores: Int
    public init(db: Database, cores: Int = ProcessInfo.processInfo.processorCount) {
        self.db = db
        self.cores = cores
    }

    public func now() throws -> ActivityNow? {
        let metrics = ActivityMetric.allCases, kinds = ActivityKind.allCases
        let columns = metrics.map(\.rawValue) + kinds.map(\.rawValue)
        let row = try db.prepare("SELECT timestamp, builds, \(columns.joined(separator: ", ")) FROM activity_samples ORDER BY timestamp DESC LIMIT 1")
        defer { row.finalize() }
        guard row.step() else { return nil }
        let values = numbers(row, metrics, from: 2)
        var top: [ActivityKind: [ActivityUse]] = [:]
        for (i, kind) in kinds.enumerated() { top[kind] = Self.uses(row.string(Int32(2 + metrics.count + i))) }
        if top[.network]?.isEmpty != false {
            // Network by app is only looked at every five minutes, so the last look still stands.
            let look = try db.prepare("SELECT top_network FROM activity_samples WHERE top_network <> '' AND timestamp > ?1 ORDER BY timestamp DESC LIMIT 1")
            defer { look.finalize() }
            try look.bind(1, row.int(0) - 600)
            if look.step() { top[.network] = Self.uses(look.string(0)) }
        }
        return ActivityNow(date: Date(timeIntervalSince1970: row.double(0)),
                           level: .of(load1: values[.load1] ?? 0, load5: values[.load5] ?? 0, memoryFree: values[.memoryFree] ?? 100, cores: cores),
                           builds: row.int(1), top: top, values: values)
    }

    /// Averages for the charts, one point for each stretch of `bucket` seconds that has a reading.
    public func points(from: Date, to: Date, bucket: Int) throws -> [ActivityPoint] {
        let metrics = ActivityMetric.charted
        let averages = metrics.map { "AVG(\($0.rawValue))" }.joined(separator: ", ")
        let rows = try db.prepare("SELECT timestamp / ?1 * ?1, \(averages) FROM activity_samples WHERE timestamp BETWEEN ?2 AND ?3 GROUP BY 1 ORDER BY 1")
        defer { rows.finalize() }
        try rows.bind(1, bucket)
        try bind(rows, from, to, at: 2)
        var points: [ActivityPoint] = []
        while rows.step() {
            points.append(ActivityPoint(date: Date(timeIntervalSince1970: rows.double(0)), values: numbers(rows, metrics, from: 1)))
        }
        return points
    }

    /// Apps by their average over the whole time. Long times use every few minutes, which keeps this quick.
    public func top(from: Date, to: Date, kinds: [ActivityKind] = ActivityKind.allCases, limit: Int = 8,
                    whileFansRun: Bool = false) throws -> [ActivityKind: [ActivityUse]] {
        let every = max(1, Int(to.timeIntervalSince(from) / 60) / 2_000)
        let rows = try db.prepare("SELECT \(kinds.map(\.rawValue).joined(separator: ", ")) FROM activity_samples WHERE timestamp BETWEEN ?1 AND ?2 AND timestamp / 60 % ?3 = 0\(whileFansRun ? " AND fan_rpm >= \(FanHistory.running)" : "")")
        defer { rows.finalize() }
        try bind(rows, from, to, at: 1)
        try rows.bind(3, every)
        var sums = [[String: Double]](repeating: [:], count: kinds.count), counts = [Int](repeating: 0, count: kinds.count)
        while rows.step() {
            for i in kinds.indices {
                let uses = Self.uses(rows.string(Int32(i)))
                if uses.isEmpty { continue }
                counts[i] += 1
                for use in uses { sums[i][use.name, default: 0] += use.value }
            }
        }
        var top: [ActivityKind: [ActivityUse]] = [:]
        for (i, kind) in kinds.enumerated() {
            let count = Double(counts[i])
            var uses: [ActivityUse] = sums[i].map { ActivityUse(name: $0.key, value: $0.value / count) }
            uses.sort { (a: ActivityUse, b: ActivityUse) -> Bool in
                a.value == b.value ? a.name < b.name : a.value > b.value
            }
            top[kind] = Array(uses.prefix(limit))
        }
        return top
    }

    /// Breaks under 10 minutes belong to the same spell. One late reading may bridge up to 30.
    public func overload(from: Date, to: Date, naming limit: Int = 40) throws -> ActivityOverload {
        let rows = try db.prepare("SELECT timestamp, load1, load5, memory_free FROM activity_samples WHERE timestamp BETWEEN ?1 AND ?2 ORDER BY timestamp")
        defer { rows.finalize() }
        try bind(rows, from, to, at: 1)
        var result = ActivityOverload()
        var spell: (start: Double, end: Double, load: Double, free: Double)?
        // The highest load and lowest memory since the spell's last overloaded minute.
        var since = (load: 0.0, free: 100.0), readingsSince = 0, last: Double?
        func close() {
            guard let s = spell else { return }
            result.spells.append(ActivitySpell(start: Date(timeIntervalSince1970: s.start), end: Date(timeIntervalSince1970: s.end),
                                               peakLoad: s.load, lowestMemoryFree: Int(s.free)))
            spell = nil
        }
        while rows.step() {
            let time = rows.double(0), load = rows.double(1), free = rows.double(3)
            if let s = spell, time - s.end >= (readingsSince == 0 ? 1800 : 600) { close() }
            since = (max(since.load, load), min(since.free, free))
            readingsSince += 1
            if ActivityLevel.of(load1: load, load5: rows.double(2), memoryFree: free, cores: cores) == .overloaded {
                let gap = last.map { Int(time - $0 + 30) / 60 } ?? 1
                result.minutes += (1...30).contains(gap) ? gap : 1
                spell = spell.map { ($0.start, time, max($0.load, since.load), min($0.free, since.free)) } ?? (time, time, load, free)
                since = (0, 100)
                readingsSince = 0
            }
            last = time
        }
        close()
        result.spells.reverse()
        for i in result.spells.indices.prefix(limit) {
            let top = try top(from: result.spells[i].start, to: result.spells[i].end, kinds: [.cpu, .memory], limit: 1)
            result.spells[i].topCPU = top[.cpu]?.first
            result.spells[i].topMemory = top[.memory]?.first
        }
        return result
    }

    private func bind(_ rows: Statement, _ from: Date, _ to: Date, at index: Int32) throws {
        try rows.bind(index, Int64(from.timeIntervalSince1970))
        try rows.bind(index + 1, Int64(to.timeIntervalSince1970))
    }

    private func numbers(_ row: Statement, _ metrics: [ActivityMetric], from first: Int32) -> [ActivityMetric: Double] {
        var values: [ActivityMetric: Double] = [:]
        for (i, metric) in metrics.enumerated() where !row.isNull(first + Int32(i)) { values[metric] = row.double(first + Int32(i)) }
        return values
    }

    /// "Safari=812;Notes=95". A name may hold an equals sign, a number can't.
    static func uses(_ list: String?) -> [ActivityUse] {
        guard let list, !list.isEmpty else { return [] }
        return list.split(separator: ";").compactMap { part in
            guard let equals = part.lastIndex(of: "="), let value = Double(part[part.index(after: equals)...]) else { return nil }
            return ActivityUse(name: String(part[..<equals]), value: value)
        }
    }
}
