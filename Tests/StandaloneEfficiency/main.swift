import Foundation
import CSQLite

// A cap must never raise brightness or apply on AC. Restore respects overrides.
precondition(BrightnessSaverPolicy.target(current: 90, cap: 50, enabled: true, onBattery: true) == 50)
precondition(BrightnessSaverPolicy.target(current: 30, cap: 50, enabled: true, onBattery: true) == nil)
precondition(BrightnessSaverPolicy.target(current: 90, cap: 50, enabled: false, onBattery: true) == nil)
precondition(BrightnessSaverPolicy.target(current: 90, cap: 50, enabled: true, onBattery: false) == nil)
precondition(BrightnessSaverPolicy.target(current: .nan, cap: 50, enabled: true, onBattery: true) == nil)
precondition(BrightnessSaverPolicy.target(current: 90, cap: 150, enabled: true, onBattery: true) == nil)
precondition(BrightnessSaverPolicy.shouldRestore(current: 50.1, applied: 50))
precondition(!BrightnessSaverPolicy.shouldRestore(current: 35, applied: 50))
precondition(!BrightnessSaverPolicy.shouldRestore(current: 75, applied: 50))
precondition(!BrightnessSaverPolicy.shouldRestore(current: .nan, applied: 50))

let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: dir) }
let path = dir.appendingPathComponent("data.db").path
do {
    let writer = try Database(path: path)
    try writer.setMeta(key: "test", value: "preserved")
}
try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
do {
    let reader = try Database(path: path, readOnly: true)
    precondition(reader.meta(key: "test") == "preserved")
    let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as! NSNumber
    precondition(mode.intValue == 0o644, "Reader changed permissions")
    var refusedWrite = false
    do { try reader.setMeta(key: "test", value: "changed") } catch { refusedWrite = true }
    precondition(refusedWrite && reader.meta(key: "test") == "preserved")
}
let absent = dir.appendingPathComponent("missing.db").path
var refusedCreate = false
do { _ = try Database(path: absent, readOnly: true) } catch { refusedCreate = true }
precondition(refusedCreate && !FileManager.default.fileExists(atPath: absent))
print("PASS: saver never raises brightness, stays off on AC/when disabled, rejects invalid inputs, preserves manual overrides; read-only DB preserves data/permissions, refuses writes and cannot create a missing DB.")
