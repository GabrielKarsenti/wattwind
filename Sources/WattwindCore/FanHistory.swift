import Foundation

/// A stretch of time the fans were running.
public struct FanRun: Identifiable, Equatable, Sendable {
    public let start: Date
    public internal(set) var end: Date
    public internal(set) var minutes: Int
    public internal(set) var average: Double
    public internal(set) var fastest: Double
    public internal(set) var hottest: Double?
    public internal(set) var topCPU: ActivityUse?
    public var id: Date { start }
}

/// How long the fans spent between two speeds, and how hot the Mac was then.
public struct FanBand: Identifiable, Equatable, Sendable {
    /// 0 for off. The last one has no upper end.
    public let from: Double
    public let to: Double?
    public internal(set) var minutes = 0
    public internal(set) var cpu: Double?
    public internal(set) var watts: Double?
    public var id: Double { from }
}

/// What the fans did over a time. Every number counts recorded minutes, so time asleep isn't in it.
public struct FanHistory: Sendable {
    /// Below this a fan is off. It also hides the odd reading of 1 or 2.
    static let running = 100.0
    static let steps: [Double] = [0, 2_000, 3_000, 4_000, 5_000]

    public internal(set) var minutes = 0
    public internal(set) var running = 0
    /// While the fans ran, by the faster fan.
    public internal(set) var average: Double?
    public internal(set) var fastest: Double?
    public internal(set) var fastestAt: Date?
    /// Minutes a program set the speed instead of macOS.
    public internal(set) var setByProgram = 0
    /// The first minute that has both fans on their own. Before it there is only the faster one.
    public internal(set) var eachSince: Date?
    public internal(set) var eachAverage: [Double?] = [nil, nil]
    public internal(set) var bands: [FanBand] = []
    /// Newest first.
    public internal(set) var runs: [FanRun] = []
    /// The apps that used the most while the fans ran.
    public internal(set) var top: [ActivityKind: [ActivityUse]] = [:]

    public var share: Double? { minutes > 0 ? Double(running) / Double(minutes) : nil }
}

private struct Mean {
    var sum = 0.0, count = 0
    var value: Double? { count > 0 ? sum / Double(count) : nil }
    mutating func add(_ v: Double?) { if let v { sum += v; count += 1 } }
}

extension ActivityHistory {
    /// `naming` is how many of the newest runs get the app that used the most CPU. Nil when no fan was ever read.
    public func fans(from: Date, to: Date, naming limit: Int = 0) throws -> FanHistory? {
        let rows = try db.prepare("""
            SELECT timestamp, fan_rpm, fan1_rpm, fan2_rpm, fans_set, cpu_hottest, watts FROM activity_samples
            WHERE fan_rpm IS NOT NULL AND timestamp BETWEEN ?1 AND ?2 ORDER BY timestamp
            """)
        defer { rows.finalize() }
        try rows.bind(1, Int64(from.timeIntervalSince1970))
        try rows.bind(2, Int64(to.timeIntervalSince1970))
        func number(_ i: Int32) -> Double? { rows.isNull(i) ? nil : rows.double(i) }

        var result = FanHistory(), speed = Mean(), each = [Mean(), Mean()]
        let steps = FanHistory.steps
        var bands = [(cpu: Mean, watts: Mean, minutes: Int)](repeating: (Mean(), Mean(), 0), count: steps.count + 1)
        var run: (FanRun, Mean)?, last: Double?
        func close() {
            if case (var done, let mean)? = run {
                done.average = mean.value ?? 0
                result.runs.append(done)
            }
            run = nil
        }
        while rows.step() {
            let time = rows.double(0), rpm = rows.double(1), cpu = number(5), date = Date(timeIntervalSince1970: time)
            result.minutes += 1
            if rows.int(4) == 1 { result.setByProgram += 1 }
            let on = rpm >= FanHistory.running
            let band = on ? (steps.lastIndex { rpm >= $0 } ?? 0) + 1 : 0
            bands[band].minutes += 1
            bands[band].cpu.add(cpu)
            bands[band].watts.add(number(6))
            if let first = number(2) {
                if result.eachSince == nil { result.eachSince = date }
                if on { each[0].add(first); each[1].add(number(3)) }
            }
            // Fans that stop for under 5 minutes are still on the same run. A gap in the readings ends it after 10.
            if let (r, _) = run, let last, time - last > 600 || time - r.end.timeIntervalSince1970 >= 300 { close() }
            last = time
            guard on else { continue }
            result.running += 1
            speed.add(rpm)
            if rpm > result.fastest ?? 0 { result.fastest = rpm; result.fastestAt = date }
            var (r, mean) = run ?? (FanRun(start: date, end: date, minutes: 0, average: 0, fastest: 0), Mean())
            r.end = date
            r.minutes += 1
            r.fastest = max(r.fastest, rpm)
            if let cpu { r.hottest = max(r.hottest ?? cpu, cpu) }
            mean.add(rpm)
            run = (r, mean)
        }
        close()
        guard result.minutes > 0 else { return nil }
        result.average = speed.value
        result.eachAverage = each.map(\.value)
        result.runs.reverse()
        for (i, b) in bands.enumerated() {
            var band = FanBand(from: i == 0 ? 0 : max(FanHistory.running, steps[i - 1]), to: i == 0 ? FanHistory.running : i < steps.count ? steps[i] : nil)
            band.minutes = b.minutes
            band.cpu = b.cpu.value
            band.watts = b.watts.value
            result.bands.append(band)
        }
        guard limit > 0 else { return result }
        for i in result.runs.indices.prefix(limit) {
            result.runs[i].topCPU = try top(from: result.runs[i].start, to: result.runs[i].end, kinds: [.cpu], limit: 1)[.cpu]?.first
        }
        result.top = try top(from: from, to: to, kinds: [.cpu, .gpu, .power], whileFansRun: true)
        return result
    }
}
