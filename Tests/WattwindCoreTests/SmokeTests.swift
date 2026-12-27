import XCTest
@testable import WattwindCore

final class SmokeTests: XCTestCase {
    func testListAllPids() {
        let pids = ProcessInfoReader.listAllPids()
        XCTAssertGreaterThan(pids.count, 10, "should find some processes")
        XCTAssertTrue(pids.contains(getpid()), "self pid should be in list")
    }

    func testSelfRusage() {
        guard let r = ProcessInfoReader.rusage(pid: getpid()) else {
            XCTFail("self rusage must succeed"); return
        }
        XCTAssertGreaterThan(r.userTimeNs + r.systemTimeNs, 0)
        XCTAssertTrue(r.rusageVersion == 4 || r.rusageVersion == 6)
    }

    func testProcessEnumerationIsNotTruncated() throws {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        try ps.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        let expected = String(decoding: data, as: UTF8.self).split(separator: "\n").count
        let actual = ProcessInfoReader.listAllPids().count
        // Allow ordinary process churn, but catch count-versus-byte truncation.
        XCTAssertGreaterThan(actual, expected * 3 / 4)
    }

    func testDatabaseRoundtrip() throws {
        let tmp = NSTemporaryDirectory() + "wattwind_test_\(getpid()).db"
        try? FileManager.default.removeItem(atPath: tmp)
        defer { try? FileManager.default.removeItem(atPath: tmp) }

        let db = try Database(path: tmp)
        try db.setMeta(key: "energy_unit_factor", value: "1.42e-9")
        XCTAssertEqual(db.meta(key: "energy_unit_factor"), "1.42e-9")

        let sampler = Sampler(db: db)
        try sampler.sampleOnce()  // baseline
        // küçük bir CPU yükü
        var x = 0; for i in 0..<200_000 { x &+= i }
        _ = x
        Thread.sleep(forTimeInterval: 0.5)
        try sampler.sampleOnce()  // delta

        let r = try Reporter(db: db).stats()
        XCTAssertGreaterThan(r.sampleCount, 0)

        // The first reading only sets a starting point, so one row about the whole Mac.
        let row = try db.prepare("SELECT COUNT(*), MAX(cpu), MAX(processes), MAX(LENGTH(top_memory)) FROM activity_samples;")
        defer { row.finalize() }
        XCTAssertTrue(row.step())
        XCTAssertEqual(row.int64(0), 1)
        XCTAssertGreaterThan(row.int64(2), 50)
        XCTAssertGreaterThan(row.int64(3), 0)
    }

    func testPowerSourceReadsWithoutCrashing() {
        _ = PowerSourceReader.current()
    }

    func testEnergyFormatter() {
        XCTAssertTrue(EnergyFormatter.format(rawEnergy: 1000, factor: nil).contains("score"))
        XCTAssertTrue(EnergyFormatter.format(rawEnergy: 1_000_000_000, factor: 1.0).contains("kJ") ||
                      EnergyFormatter.format(rawEnergy: 1_000_000_000, factor: 1.0).contains("J"))
    }
}
