import Foundation
import CSQLite

public enum DatabaseError: Error, CustomStringConvertible {
    case open(String)
    case prepare(String)
    case step(String)
    case bind(String)

    public var description: String {
        switch self {
        case .open(let m): return "DB open failed: \(m)"
        case .prepare(let m): return "DB prepare failed: \(m)"
        case .step(let m): return "DB step failed: \(m)"
        case .bind(let m): return "DB bind failed: \(m)"
        }
    }
}

public final class Database {
    private var handle: OpaquePointer?
    public let path: String
    public let isReadOnly: Bool

    public static func defaultPath() -> String {
        let home = NSHomeDirectory()
        let newDir = "\(home)/Library/Application Support/Wattwind"
        let fm = FileManager.default
        try? fm.createDirectory(
            atPath: newDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: newDir)
        return "\(newDir)/data.db"
    }

    public init(path: String, readOnly: Bool = false) throws {
        self.path = path
        self.isReadOnly = readOnly
        var h: OpaquePointer?
        let flags = readOnly ? (SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX) : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX)
        let rc = sqlite3_open_v2(path, &h, flags, nil)
        guard rc == SQLITE_OK, let h else {
            let msg = h.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            sqlite3_close(h)
            throw DatabaseError.open(msg)
        }
        self.handle = h
        try exec("PRAGMA busy_timeout=2500;")
        if readOnly {
            if sqlite3_exec(h, "SELECT 1 FROM sqlite_schema LIMIT 1", nil, nil, nil) == SQLITE_CANTOPEN {
                // While nothing else has it open, a WAL database has no side files, and a read-only connection can't create them.
                // So open it for writing, never creating it, and refuse every change.
                sqlite3_close_v2(h)
                self.handle = nil
                var again: OpaquePointer?
                guard sqlite3_open_v2(path, &again, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let again else {
                    sqlite3_close(again)
                    throw DatabaseError.open("couldn't open the history")
                }
                self.handle = again
                try exec("PRAGMA busy_timeout=2500; PRAGMA query_only=ON;")
            }
            // Sort in memory. Otherwise every refresh writes temporary files to the disk.
            try exec("PRAGMA temp_store=MEMORY;")
            return
        }
        try exec("PRAGMA journal_mode=WAL;")
        try exec("PRAGMA synchronous=NORMAL;")
        try exec("PRAGMA busy_timeout=5000;")
        try exec("PRAGMA auto_vacuum=INCREMENTAL;")
        try migrate()
        // 600 izinlerini DB dosyası ve WAL/SHM yan dosyaları için zorla.
        // (sqlite3_open_v2 default umask'le 644 oluşturur — başka apps okuyamasın diye sıkıyoruz.)
        for suffix in ["", "-wal", "-shm"] {
            let p = path + suffix
            if FileManager.default.fileExists(atPath: p) {
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p)
            }
        }
    }

    deinit {
        if let h = handle {
            sqlite3_close_v2(h)
        }
    }

    /// For the C part of the collector, which saves its own rows through this connection.
    func withHandle<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        guard let handle else { throw DatabaseError.open("closed") }
        return try body(handle)
    }

    @discardableResult
    public func exec(_ sql: String) throws -> Int32 {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw DatabaseError.step("\(sql): \(msg)")
        }
        return rc
    }

    public func prepare(_ sql: String) throws -> Statement {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            let msg = String(cString: sqlite3_errmsg(handle))
            throw DatabaseError.prepare("\(sql): \(msg)")
        }
        return Statement(stmt: stmt)
    }

    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE;")
        do {
            let v = try body()
            try exec("COMMIT;")
            return v
        } catch {
            _ = try? exec("ROLLBACK;")
            throw error
        }
    }

    public func meta(key: String) -> String? {
        guard let stmt = try? prepare("SELECT value FROM meta WHERE key = ?;") else { return nil }
        defer { stmt.finalize() }
        try? stmt.bind(1, key)
        return stmt.step() ? stmt.string(0) : nil
    }

    public func setMeta(key: String, value: String) throws {
        guard !isReadOnly else { throw DatabaseError.step("Cannot write metadata through a read-only connection") }
        let s = try prepare("INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value;")
        defer { s.finalize() }
        try s.bind(1, key)
        try s.bind(2, value)
        _ = s.step()
    }

    private func migrate() throws {
        try transaction {
        let v = Int(meta(key: "schema_version") ?? "0") ?? 0
        if v < 1 {
            try exec(Schema.v1)
            try setMeta(key: "schema_version", value: "1")
        }
        if v < 2 {
            try exec("""
                CREATE TABLE IF NOT EXISTS display_power_samples (
                    timestamp INTEGER PRIMARY KEY,
                    brightness_percent REAL,
                    battery_watts REAL,
                    on_battery INTEGER NOT NULL,
                    battery_percent INTEGER,
                    display_awake INTEGER NOT NULL,
                    display_count INTEGER NOT NULL,
                    cpu_percent REAL,
                    uptime_seconds REAL NOT NULL
                );
                """)
            try setMeta(key: "schema_version", value: "2")
        }
        if v < 3 {
            try exec("ALTER TABLE display_power_samples ADD COLUMN vivid_running INTEGER;")
            try setMeta(key: "schema_version", value: "3")
        }
        if v < 4 {
            try exec("ALTER TABLE display_power_samples ADD COLUMN extended_brightness_percent REAL;")
            try setMeta(key: "schema_version", value: "4")
        }
        if v < 5 {
            // One row a minute about the whole Mac. NULL means there was no reading. The last six columns
            // list the apps that used the most, as "name=number;name=number".
            try exec("""
                CREATE TABLE IF NOT EXISTS activity_samples (
                    timestamp INTEGER PRIMARY KEY,
                    load1 REAL, load5 REAL, load15 REAL, cpu REAL, memory_free INTEGER,
                    swap_mb REAL, compressed_mb REAL, disk_free_gb REAL,
                    claude_sessions INTEGER, simulators INTEGER, builds INTEGER,
                    gpu REAL, gpu_memory_mb REAL, watts REAL, gpu_watts REAL,
                    cpu_temp REAL, cpu_hottest REAL, gpu_temp REAL, ssd_temp REAL, battery_temp REAL,
                    fan_rpm REAL, heat INTEGER, net_in REAL, net_out REAL, disk_read REAL, disk_write REAL,
                    swap_in REAL, swap_out REAL, fast_cores REAL, efficiency_cores REAL,
                    battery_percent INTEGER, plugged_in INTEGER,
                    app_memory_mb REAL, wired_mb REAL, cached_mb REAL, processes INTEGER,
                    top_memory TEXT, top_cpu TEXT, top_gpu TEXT, top_disk TEXT, top_power TEXT, top_network TEXT
                );
                """)
            try setMeta(key: "schema_version", value: "5")
        }
        if v < 6 {
            // fan_rpm is the faster fan. These are each fan, and 1 when a program sets the speed instead of macOS.
            for column in ["fan1_rpm REAL", "fan2_rpm REAL", "fans_set INTEGER"] {
                try exec("ALTER TABLE activity_samples ADD COLUMN \(column);")
            }
            try setMeta(key: "schema_version", value: "6")
        }
        }
    }
}

// MARK: - Statement wrapper

public final class Statement {
    private var stmt: OpaquePointer?

    init(stmt: OpaquePointer) { self.stmt = stmt }

    public func finalize() {
        if let s = stmt { sqlite3_finalize(s); stmt = nil }
    }

    deinit { finalize() }

    @discardableResult
    public func step() -> Bool {
        guard let s = stmt else { return false }
        return sqlite3_step(s) == SQLITE_ROW
    }

    public func reset() {
        if let s = stmt { sqlite3_reset(s); sqlite3_clear_bindings(s) }
    }

    public func bind(_ idx: Int32, _ v: Int64) throws {
        let rc = sqlite3_bind_int64(stmt, idx, v)
        if rc != SQLITE_OK { throw DatabaseError.bind("int64 \(idx)") }
    }
    public func bind(_ idx: Int32, _ v: Int) throws { try bind(idx, Int64(v)) }
    public func bind(_ idx: Int32, _ v: Int32) throws { try bind(idx, Int64(v)) }
    public func bind(_ idx: Int32, _ v: UInt64) throws { try bind(idx, Int64(bitPattern: v)) }
    public func bind(_ idx: Int32, _ v: Double) throws {
        let rc = sqlite3_bind_double(stmt, idx, v)
        if rc != SQLITE_OK { throw DatabaseError.bind("double \(idx)") }
    }
    public func bind(_ idx: Int32, _ v: String?) throws {
        let rc: Int32
        if let v {
            rc = v.withCString { bt_bind_text(stmt, idx, $0) }
        } else {
            rc = sqlite3_bind_null(stmt, idx)
        }
        if rc != SQLITE_OK { throw DatabaseError.bind("text \(idx)") }
    }
    public func bindNull(_ idx: Int32) throws {
        let rc = sqlite3_bind_null(stmt, idx)
        if rc != SQLITE_OK { throw DatabaseError.bind("null \(idx)") }
    }

    public func int64(_ col: Int32) -> Int64 { sqlite3_column_int64(stmt, col) }
    public func int(_ col: Int32) -> Int { Int(sqlite3_column_int64(stmt, col)) }
    public func double(_ col: Int32) -> Double { sqlite3_column_double(stmt, col) }
    public func string(_ col: Int32) -> String? {
        guard let cstr = sqlite3_column_text(stmt, col) else { return nil }
        return String(cString: cstr)
    }
    public func isNull(_ col: Int32) -> Bool { sqlite3_column_type(stmt, col) == SQLITE_NULL }
}

// MARK: - Schema

enum Schema {
    static let v1 = """
    CREATE TABLE IF NOT EXISTS samples (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        timestamp INTEGER NOT NULL,
        pid INTEGER NOT NULL,
        proc_start_sec INTEGER NOT NULL,
        bundle_id TEXT,
        display_name TEXT,
        exec_path TEXT,
        cpu_user_ns INTEGER NOT NULL,
        cpu_system_ns INTEGER NOT NULL,
        energy_billed_raw INTEGER,
        energy_serviced_raw INTEGER,
        pkg_idle_wakeups INTEGER,
        interrupt_wakeups INTEGER,
        disk_read_bytes INTEGER,
        disk_write_bytes INTEGER,
        is_on_battery INTEGER NOT NULL,
        battery_percent INTEGER,
        rusage_version INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_samples_time ON samples(timestamp);
    CREATE INDEX IF NOT EXISTS idx_samples_bundle ON samples(bundle_id, timestamp);

    CREATE TABLE IF NOT EXISTS hourly_aggregates (
        hour_epoch INTEGER NOT NULL,
        bundle_id TEXT NOT NULL,
        display_name TEXT,
        total_energy_raw INTEGER,
        total_cpu_ns INTEGER,
        total_wakeups INTEGER,
        sample_count INTEGER,
        avg_battery_percent REAL,
        on_battery_seconds INTEGER,
        PRIMARY KEY (hour_epoch, bundle_id)
    );

    CREATE TABLE IF NOT EXISTS sleep_periods (
        sleep_start INTEGER PRIMARY KEY,
        sleep_end INTEGER
    );

    CREATE TABLE IF NOT EXISTS battery_events (
        timestamp INTEGER PRIMARY KEY,
        event_type TEXT NOT NULL,
        battery_percent INTEGER
    );

    CREATE TABLE IF NOT EXISTS meta (
        key TEXT PRIMARY KEY,
        value TEXT
    );
    """
}
