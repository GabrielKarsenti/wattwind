import Foundation
import WattwindCore

struct AnalyticsSnapshot {
    var brightnessImpact = BrightnessImpactSummary()
    var batteryUsage = BatteryUsageEstimate()
    var apps: [GroupedApp] = []
    var totalUserEnergy: Int64 = 0
    var batteryTimeline: [BatterySample] = []
    var sleepPeriods: [SleepInterval] = []
    var sparklines: [String: [Double]] = [:]
    var compare = PeriodCompare(currentTotalEnergy: 0, previousTotalEnergy: 0, hasPrevious: false)
    var anomalies: [String: AppAnomaly] = [:]
    var hero = HeroSummary(firstPercent: nil, lastPercent: nil, onBatterySeconds: 0, onAcSeconds: 0, sleepSeconds: 0, topThree: [], totalUserEnergy: 0)
    var stats = DBStats()
}

/// One read-only SQLite connection, confined to this actor. Queries never block
/// the main thread or run migrations/chmod/WAL setup on a refresh.
actor AnalyticsStore {
    private let path: String
    private var database: Database?
    init(path: String) { self.path = path }
    private func connection() throws -> Database {
        if let database { return database }
        let db = try Database(path: path, readOnly: true)
        database = db
        return db
    }

    /// The latest minute and today's overloads. `history` adds what only the Activity page shows.
    func activity(range: TimeRange, history: Bool) throws -> ActivitySnapshot {
        let reader = ActivityHistory(db: try connection()), end = Date()
        var result = ActivitySnapshot()
        result.now = try reader.now()
        result.today = try reader.overload(from: Calendar.current.startOfDay(for: end), to: end, naming: 0)
        result.range = range
        if result.now?[.fans] != nil {
            result.fansLately = try reader.fans(from: end.addingTimeInterval(-86_400), to: end)
            result.fanLine = try reader.points(from: end.addingTimeInterval(-86_400), to: end, bucket: 600)
        }
        guard history else { return result }
        result.hasHistory = true
        let start = end.addingTimeInterval(-Double(range.seconds))
        result.points = try reader.points(from: start, to: end, bucket: range.bucketSeconds)
        try Task.checkCancellation()
        result.top = try reader.top(from: start, to: end)
        result.overload = try reader.overload(from: start, to: end)
        try Task.checkCancellation()
        if result.now?[.fans] != nil { result.fans = try reader.fans(from: start, to: end, naming: FanPage.runs) }
        return result
    }

    /// Only the apps and their share of the battery, for the dropdown.
    func apps(range: TimeRange, onBattery: Bool, showSystem: Bool) throws -> (apps: [GroupedApp], usage: BatteryUsageEstimate) {
        try Task.checkCancellation()
        let reporter = Reporter(db: try connection()), r = DateRange.since(range.seconds)
        return try apps(reporter: reporter, range: r, onBattery: onBattery, showSystem: showSystem)
    }
    private func apps(reporter: Reporter, range: DateRange, onBattery: Bool, showSystem: Bool) throws -> (apps: [GroupedApp], usage: BatteryUsageEstimate) {
        let grouped = AppGrouping.group(try reporter.allApps(range: range, onlyBattery: onBattery))
        let usage = try reporter.batteryUsage(range: range)
        let visible = (showSystem ? grouped : grouped.filter { !$0.isSystem }).sorted {
            let left = $0.memberKeys.reduce(0.0) { $0 + (usage.pointsByKey[$1] ?? 0) }
            let right = $1.memberKeys.reduce(0.0) { $0 + (usage.pointsByKey[$1] ?? 0) }
            return left == right ? $0.energyRaw > $1.energyRaw : left > right
        }
        return (visible, usage)
    }

    func load(range: TimeRange, onBattery: Bool, showSystem: Bool) throws -> AnalyticsSnapshot {
        try Task.checkCancellation()
        let db = try connection()
        var result = AnalyticsSnapshot()
        let reporter = Reporter(db: db)
        let r = DateRange.since(range.seconds)
        result.brightnessImpact = try reporter.brightnessImpact(range: r)

        let (visible, usage) = try apps(reporter: reporter, range: r, onBattery: onBattery, showSystem: showSystem)
        result.batteryUsage = usage

        let bat = try reporter.batteryTimeline(range: r, bucketSeconds: range.bucketSeconds)
            .map { BatterySample(date: Date(timeIntervalSince1970: TimeInterval($0.bucket)),
                                 percent: $0.percent, onBattery: $0.onBattery) }
        let sleep = try reporter.sleepPeriods(range: r).map {
            SleepInterval(start: Date(timeIntervalSince1970: TimeInterval($0.start)),
                          end: Date(timeIntervalSince1970: TimeInterval($0.end)))
        }
        let bs = try reporter.batterySummary(range: r)

        // Sparkline'lar (sidebar mini grafik)
        let sparkBuckets = 32
        let sparkBucketSec = max(60, Int(range.seconds) / sparkBuckets)
        let rawSpark = try reporter.sparklineBuckets(range: r, bucketSeconds: sparkBucketSec, onlyBattery: onBattery)
        var sparkOut: [String: [Double]] = [:]
        // Tüm bucket'ları aynı X eksenine hizala
        let firstBucket = (r.from / Int64(sparkBucketSec)) * Int64(sparkBucketSec)
        let lastBucket  = (r.to   / Int64(sparkBucketSec)) * Int64(sparkBucketSec)
        let bucketCount = Int((lastBucket - firstBucket) / Int64(sparkBucketSec)) + 1
        for app in visible {
            var series = [Double](repeating: 0, count: max(1, min(bucketCount, sparkBuckets * 2)))
            for key in app.memberKeys {
                guard let pts = rawSpark[key] else { continue }
                for (b, e) in pts {
                    let idx = Int((b - firstBucket) / Int64(sparkBucketSec))
                    if idx >= 0 && idx < series.count {
                        series[idx] += Double(max(0, e))
                    }
                }
            }
            sparkOut[app.id] = series
        }

        // Önceki periyot karşılaştırması — aynı uzunlukta range, daha eski
        let prevRange = DateRange(from: r.from - range.seconds, to: r.from)
        let prevByKey = (try? reporter.energyByGroupKey(range: prevRange, onlyBattery: onBattery)) ?? [:]
        let st = try reporter.stats()
        let oldestSec = st.oldest
        let hasPrevious: Bool = {
            guard let o = oldestSec else { return false }
            // Önceki range'in çoğunu kapsayacak kadar eski veri var mı
            return o <= prevRange.from + range.seconds / 2
        }()
        let prevTotal: Int64 = visible.reduce(Int64(0)) { acc, app in
            let s = app.memberKeys.reduce(Int64(0)) { $0 + max(prevByKey[$1] ?? 0, 0) }
            return acc + s
        }
        let curTotal = visible.reduce(Int64(0)) { $0 + max($1.energyRaw, 0) }
        result.compare = PeriodCompare(currentTotalEnergy: curTotal, previousTotalEnergy: prevTotal, hasPrevious: hasPrevious)

        // Per-app anomali — current/previous oranı ≥ 2 ve previous yeterince büyükse
        var anomalies: [String: AppAnomaly] = [:]
        if hasPrevious {
            for app in visible {
                let prevEnergy = app.memberKeys.reduce(Int64(0)) { $0 + max(prevByKey[$1] ?? 0, 0) }
                guard prevEnergy > 10000, app.energyRaw > prevEnergy * 2 else { continue }
                let ratio = Double(app.energyRaw) / Double(prevEnergy)
                anomalies[app.id] = AppAnomaly(
                    ratio: ratio,
                    label: ratio >= 10 ? "×10+ normalden" : String(format: "×%.0f normalden", ratio)
                )
            }
        }
        result.anomalies = anomalies

        result.apps = visible
        result.totalUserEnergy = visible.reduce(Int64(0)) { $0 + max($1.energyRaw, 0) }
        result.batteryTimeline = bat
        result.sleepPeriods = sleep
        result.sparklines = sparkOut
        result.hero = HeroSummary(
            firstPercent: bs.firstPercent,
            lastPercent: bs.lastPercent,
            onBatterySeconds: bs.onBatterySeconds,
            onAcSeconds: bs.onAcSeconds,
            sleepSeconds: bs.sleepSeconds,
            topThree: Array(visible.prefix(3)),
            totalUserEnergy: visible.reduce(Int64(0)) { $0 + max($1.energyRaw, 0) }
        )
        result.stats = DBStats(
            sampleCount: st.sampleCount,
            sizeBytes: st.dbBytes,
            oldest: st.oldest.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            newest: st.newest.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            calibrationFactor: st.calibrationFactor
        )



        return result
    }

    func averageWatts(fullWh: Double) throws -> Double? {
        try Reporter(db: connection()).averageBatteryWatts(rangeSec: 3600, fullWh: fullWh)?.watts
    }

    func detail(app: GroupedApp, range: TimeRange) throws -> [TimelineSample] {
        try Task.checkCancellation()
        return try Reporter(db: connection()).appTimelineMulti(groupKeys: app.memberKeys,
                range: .since(range.seconds), bucketSeconds: range.bucketSeconds).map {
            TimelineSample(date: Date(timeIntervalSince1970: TimeInterval($0.bucket)),
                           energyRaw: $0.energyRaw, cpuNs: $0.cpuNs)
        }
    }
}
