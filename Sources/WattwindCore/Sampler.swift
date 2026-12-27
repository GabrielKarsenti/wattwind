import Foundation
import CActivity
import Darwin

public struct SampleBaseline {
    var userTimeNs: UInt64
    var systemTimeNs: UInt64
    var pkgIdleWakeups: UInt64
    var interruptWakeups: UInt64
    var diskRead: UInt64
    var diskWrite: UInt64
    var billedEnergy: UInt64
    var servicedEnergy: UInt64
    var hasActivity: Bool {
        userTimeNs != 0 || systemTimeNs != 0 || pkgIdleWakeups != 0 || interruptWakeups != 0 ||
        diskRead != 0 || diskWrite != 0 || billedEnergy != 0 || servicedEnergy != 0
    }

    /// What was used since an earlier reading. A counter that went down counts as nothing used.
    func since(_ earlier: SampleBaseline) -> SampleBaseline {
        func d(_ now: UInt64, _ before: UInt64) -> UInt64 { now >= before ? now - before : 0 }
        return SampleBaseline(
            userTimeNs: d(userTimeNs, earlier.userTimeNs), systemTimeNs: d(systemTimeNs, earlier.systemTimeNs),
            pkgIdleWakeups: d(pkgIdleWakeups, earlier.pkgIdleWakeups), interruptWakeups: d(interruptWakeups, earlier.interruptWakeups),
            diskRead: d(diskRead, earlier.diskRead), diskWrite: d(diskWrite, earlier.diskWrite),
            billedEnergy: d(billedEnergy, earlier.billedEnergy), servicedEnergy: d(servicedEnergy, earlier.servicedEnergy))
    }
}

/// Takes one reading of the whole Mac a minute and saves it three ways: a row about the Mac, a row about the
/// battery and display, and a row for each of the user's processes that did something.
public final class Sampler {
    private struct ProcessID: Hashable { let pid: pid_t; let started: UInt64 }
    private struct Known { var totals: SampleBaseline; let startSeconds: UInt64; let app: ProcessMetadata }

    /// Where the log pages go. Empty when there is no log.
    public static let logFolderKey = "activity_log_folder"

    private let db: Database
    private let interval: TimeInterval
    private let resolver = BundleResolver()
    private var known: [ProcessID: Known] = [:]
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "wattwind.sampler", qos: .userInitiated)
    private var hasStartingPoint = false
    private var lastLook = Date.distantPast

    public init(db: Database, interval: TimeInterval = 60) {
        self.db = db
        self.interval = max(1, interval)
    }

    /// Reads on the minute by the clock, so a reading is taken right after the Mac wakes and missed ones don't pile up.
    public func startTimer() {
        guard timer == nil else { return }
        queue.async { [self] in
            report { try sampleOnce() } // only sets a starting point
        }
        queue.asyncAfter(deadline: .now() + 3) { [self] in
            tick()
            let now = Date().timeIntervalSince1970
            let next = (now / interval).rounded(.down) * interval + interval
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(wallDeadline: .now() + (next - now), repeating: interval, leeway: .milliseconds(500))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    private func tick() {
        // Network use by app and the memory of system processes take about 6 seconds, so only every fifth reading.
        let since = Date().timeIntervalSince(lastLook)
        let look = since < 0 || since >= interval * 4.5
        if look { lastLook = Date() }
        report {
            try sampleOnce(look: look)
            if look, let folder = db.meta(key: Self.logFolderKey), !folder.isEmpty {
                try db.withHandle { activity_write_pages($0, folder) }
            }
        }
    }

    private func report(_ body: () throws -> Void) {
        do { try body() } catch { FileHandle.standardError.write(Data("sample error: \(error)\n".utf8)) }
    }

    /// The first reading only sets a starting point. Every later one is saved.
    public func sampleOnce(look: Bool = false) throws {
        var reading = ActivityReading()
        guard activity_read(look ? 1 : 0, &reading) == 0 else { throw DatabaseError.step("couldn't read the list of processes") }
        let processes = UnsafeBufferPointer(start: reading.processes, count: Int(reading.process_count))
        let first = !hasStartingPoint
        hasStartingPoint = true

        let onBattery = reading.plugged_in == 0
        let percent = reading.battery_percent >= 0 ? Int64(reading.battery_percent) : nil
        var current: [ProcessID: Known] = [:]
        current.reserveCapacity(processes.count)
        var rows: [(pid: pid_t, process: Known, used: SampleBaseline)] = []

        for p in processes {
            let id = ProcessID(pid: p.pid, started: p.started)
            let totals = SampleBaseline(
                userTimeNs: p.user_time, systemTimeNs: p.system_time,
                pkgIdleWakeups: p.idle_wakeups, interruptWakeups: p.interrupt_wakeups,
                diskRead: p.disk_read, diskWrite: p.disk_written,
                billedEnergy: p.billed_energy, servicedEnergy: p.serviced_energy)
            if var process = known[id] {
                let used = totals.since(process.totals)
                process.totals = totals
                current[id] = process
                // This collector's own row is always written, because the battery timelines use it to see that it ran.
                if used.hasActivity || p.pid == getpid() { rows.append((p.pid, process, used)) }
            } else if let start = ProcessInfoReader.identity(pid: p.pid)?.startTvSec {
                current[id] = Known(totals: totals, startSeconds: start, app: resolver.resolve(pid: p.pid, startTvSec: start))
            }
        }
        known = current
        resolver.evictAll(except: []) // the names are kept in `known`
        if first { return }

        try db.transaction {
            try saveBatteryAndDisplay(reading, onBattery: onBattery, percent: percent)
            let stmt = try db.prepare("""
                INSERT INTO samples
                    (timestamp, pid, proc_start_sec, bundle_id, display_name, exec_path,
                     cpu_user_ns, cpu_system_ns,
                     energy_billed_raw, energy_serviced_raw,
                     pkg_idle_wakeups, interrupt_wakeups,
                     disk_read_bytes, disk_write_bytes,
                     is_on_battery, battery_percent, rusage_version)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,6);
                """)
            defer { stmt.finalize() }
            for row in rows {
                stmt.reset()
                try stmt.bind(1, reading.time)
                try stmt.bind(2, Int64(row.pid))
                try stmt.bind(3, Int64(row.process.startSeconds))
                try stmt.bind(4, row.process.app.bundleId)
                try stmt.bind(5, row.process.app.displayName)
                try stmt.bind(6, row.process.app.execPath)
                try stmt.bind(7, row.used.userTimeNs)
                try stmt.bind(8, row.used.systemTimeNs)
                try stmt.bind(9, row.used.billedEnergy)
                try stmt.bind(10, row.used.servicedEnergy)
                try stmt.bind(11, row.used.pkgIdleWakeups)
                try stmt.bind(12, row.used.interruptWakeups)
                try stmt.bind(13, row.used.diskRead)
                try stmt.bind(14, row.used.diskWrite)
                try stmt.bind(15, Int64(onBattery ? 1 : 0))
                if let percent { try stmt.bind(16, percent) } else { try stmt.bindNull(16) }
                _ = stmt.step()
            }
            if try db.withHandle({ activity_save($0) }) != 0 { throw DatabaseError.step("couldn't save the reading") }
        }
    }

    private func saveBatteryAndDisplay(_ reading: ActivityReading, onBattery: Bool, percent: Int64?) throws {
        let display = DisplayPowerReader.snapshot()
        let row = try db.prepare("""
            INSERT OR REPLACE INTO display_power_samples
            (timestamp, brightness_percent, battery_watts, on_battery, battery_percent,
             display_awake, display_count, cpu_percent, uptime_seconds, vivid_running, extended_brightness_percent)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """)
        defer { row.finalize() }
        try row.bind(1, reading.time)
        if let brightness = display.brightness { try row.bind(2, brightness) } else { try row.bindNull(2) }
        if onBattery, reading.battery_ma < 0, reading.battery_mv > 0 {
            try row.bind(3, LivePowerReading.compute(amperage_mA: Int(reading.battery_ma), voltage_mV: Int(reading.battery_mv)).watts)
        } else { try row.bindNull(3) }
        try row.bind(4, onBattery ? 1 : 0)
        if let percent { try row.bind(5, percent) } else { try row.bindNull(5) }
        try row.bind(6, display.awake ? 1 : 0)
        try row.bind(7, display.count)
        if reading.cpu_percent >= 0 { try row.bind(8, reading.cpu_percent) } else { try row.bindNull(8) }
        try row.bind(9, ProcessInfo.processInfo.systemUptime)
        try row.bind(10, DisplayPowerReader.isVividRunning ? 1 : 0)
        if let level = display.extendedLevel { try row.bind(11, level) } else { try row.bindNull(11) }
        _ = row.step()
    }

    /// Adds the files of readings from the stand-alone tracker. Minutes that are already there are skipped.
    public static func importReadings(from folder: URL, into db: Database) throws -> [(file: String, added: Int)] {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("raw-") && $0.pathExtension == "tsv" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return try files.map { file in
            let added = try db.withHandle { activity_import($0, file.path) }
            guard added >= 0 else { throw DatabaseError.step("couldn't import \(file.lastPathComponent)") }
            return (file.lastPathComponent, added)
        }
    }
}
