import Foundation

// With a path to a database, prints what the app would show for a day, to compare with the log pages.
if CommandLine.arguments.count == 3 {
    let history = ActivityHistory(db: try Database(path: CommandLine.arguments[1], readOnly: true))
    let day = DateFormatter(); day.dateFormat = "yyyy-MM-dd"
    let start = day.date(from: CommandLine.arguments[2])!, end = start.addingTimeInterval(86_399)
    let clock = DateFormatter(); clock.dateFormat = "h:mm a"
    let overload = try history.overload(from: start, to: end)
    for s in overload.spells.reversed() {
        print("- **\(clock.string(from: s.start)) to \(clock.string(from: s.end)):** load reached \(Int(s.peakLoad.rounded())), memory free fell to \(s.lowestMemoryFree)%. Most CPU: \(s.topCPU!.name) (\(Int(s.topCPU!.value.rounded()))%). Most memory: \(s.topMemory!.name) (\(String(format: "%.1f", s.topMemory!.value / 1024)) GB).")
    }
    print("minutes \(overload.minutes)")
    let began = Date()
    let points = try history.points(from: start.addingTimeInterval(-6 * 86_400), to: end, bucket: 3600), top = try history.top(from: start.addingTimeInterval(-6 * 86_400), to: end)
    let ranFrom = Date(), fans = try history.fans(from: start, to: end, naming: 40)
    if let fans { print("fans: \(fans.running) of \(fans.minutes) min, average \(fans.average ?? 0), fastest \(fans.fastest ?? 0), runs \(fans.runs.count), bands \(fans.bands.map(\.minutes)), \(Int(Date().timeIntervalSince(ranFrom) * 1000)) ms") }
    print("points \(points.count), kinds \(top.count), \(Int(Date().timeIntervalSince(began) * 1000)) ms")
    exit(0)
}

var failures = 0, checks = 0
func check(_ name: String, _ ok: Bool) { checks += 1; if !ok { failures += 1; print("FAILED: \(name)") } }

let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wattwind-activity-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: folder) }
let db = try Database(path: folder.appendingPathComponent("data.db").path)
let history = ActivityHistory(db: db, cores: 10)
let begin = 1_800_000_000
func date(_ minute: Int) -> Date { Date(timeIntervalSince1970: Double(begin + minute * 60)) }
func add(_ minute: Int, load: Double, load5: Double? = nil, free: Int = 80, cpu: Double = 20, gpu: String = "NULL", top: String = "") throws {
    _ = try db.exec("INSERT INTO activity_samples (timestamp, load1, load5, load15, cpu, memory_free, swap_mb, compressed_mb, disk_free_gb, claude_sessions, simulators, builds, gpu, top_cpu) VALUES (\(begin + minute * 60), \(load), \(load5 ?? load), 1, \(cpu), \(free), 0, 0, 100, 2, 0, 18, \(gpu), '\(top)')")
}

check("empty: no reading", try history.now() == nil)
check("empty: no points", try history.points(from: date(0), to: date(100), bucket: 60).isEmpty)
check("empty: no spells", try history.overload(from: date(0), to: date(100)).spells.isEmpty)
check("empty: no apps", try history.top(from: date(0), to: date(100))[.cpu] == [])

check("calm", ActivityLevel.of(load1: 19, load5: 19, memoryFree: 80, cores: 10) == .normal)
check("busy by load", ActivityLevel.of(load1: 20, load5: 25, memoryFree: 80, cores: 10) == .busy)
check("busy by memory", ActivityLevel.of(load1: 1, load5: 1, memoryFree: 30, cores: 10) == .busy)
check("overloaded by load", ActivityLevel.of(load1: 50, load5: 50, memoryFree: 80, cores: 10) == .overloaded)
check("overloaded by memory", ActivityLevel.of(load1: 1, load5: 1, memoryFree: 15, cores: 10) == .overloaded)
check("a short spike isn't an overload", ActivityLevel.of(load1: 400, load5: 10, memoryFree: 80, cores: 10) == .normal)

// Two spells: minutes 5 to 8 with a break inside, then minute 30.
for m in 0..<40 {
    let over = m == 5 || m == 8 || m == 30
    try add(m, load: over ? Double(60 + m) : m == 6 ? 90 : 5, load5: m == 6 ? 5 : nil, free: m == 7 ? 40 : 80, cpu: Double(m), gpu: m < 20 ? "NULL" : "50", top: over ? "Safari=30;a=b=10" : "Notes=4")
}
let overload = try history.overload(from: date(0), to: date(39))
check("two spells", overload.spells.count == 2)
check("newest first", overload.spells.first?.start == date(30))
check("a short break joins", overload.spells.last?.start == date(5) && overload.spells.last?.end == date(8))
check("peak includes the break", overload.spells.last?.peakLoad == 90 && overload.spells.last?.lowestMemoryFree == 40)
check("only overloaded minutes count", overload.minutes == 3)
check("names the app", overload.spells.last?.topCPU == ActivityUse(name: "Safari", value: 15))
check("no memory list, no name", overload.spells.last?.topMemory == nil)

let points = try history.points(from: date(0), to: date(39), bucket: 600)
check("points cover the time", points.count >= 4 && points.count <= 5)
check("no reading stays empty", points.first?[.gpu] == nil && points.last?[.gpu] == 50)
check("points average", try history.points(from: date(0), to: date(39), bucket: 86_400 * 365).first?[.cpu] == 19.5)

let top = try history.top(from: date(0), to: date(39))
check("apps are averaged over all minutes", top[.cpu]?.first == ActivityUse(name: "Notes", value: 37 * 4 / 40.0))
check("a name can hold an equals sign", top[.cpu]?.contains { $0.name == "a=b" } == true)
check("kinds without readings are empty", top[.network] == [])

// A gap: 25 minutes late is the same spell, 40 minutes late is a new one.
try add(100, load: 70); try add(125, load: 70); try add(165, load: 70)
let late = try history.overload(from: date(90), to: date(200))
check("one late reading joins", late.spells.count == 2 && late.spells.last?.end == date(125))
check("a late reading stands for its minutes", late.minutes == 1 + 25 + 1)

let now = try history.now()
check("now is the newest", now?.date == date(165) && now?.level == .overloaded)
check("now keeps missing readings empty", now?[.gpu] == nil && now?[.memoryFree] == 80 && now?[.claudeSessions] == 2)
check("now names the builds", now?.buildNames == ["Swift build", "compiling"])

// Fans: 4 minutes on, 2 off, 2 on, then a rest of 10, 3 fast ones, and a gap while the Mac sleeps before the last.
check("no fan, no fan history", try history.fans(from: date(0), to: date(200)) == nil)
func fan(_ minute: Int, _ rpm: Double, _ cpu: Double, each: (Double, Double)? = nil, set: Int = 0, top: String = "") throws {
    try add(1000 + minute, load: 1, top: top)
    _ = try db.exec("UPDATE activity_samples SET fan_rpm = \(rpm), cpu_hottest = \(cpu), watts = \(rpm / 100), fans_set = \(set)\(each.map { ", fan1_rpm = \($0.0), fan2_rpm = \($0.1)" } ?? "") WHERE timestamp = \(begin + (1000 + minute) * 60)")
}
for m in 0..<4 { try fan(m, 1600, 60, top: "Safari=30") }
for m in 4..<6 { try fan(m, 0, 50, top: "Notes=90") }
for m in 6..<8 { try fan(m, 2400, 70, top: "Safari=60") }
for m in 8..<18 { try fan(m, m == 9 ? 1 : 0, 40, each: (0, 0)) }
for m in 18..<21 { try fan(m, 5600, 100, each: (5200, 5600), set: 1, top: "Xcode=500") }
try fan(100, 3000, 80, each: (2900, 3000))
let fans = try history.fans(from: date(1000), to: date(1200), naming: 10)!
check("a row for every minute", fans.minutes == 22 && fans.running == 10)
check("average only counts running", fans.average == 3100)
check("fastest and when", fans.fastest == 5600 && fans.fastestAt == date(1018))
check("minutes set by a program", fans.setByProgram == 3)
check("each fan since", fans.eachSince == date(1008) && fans.eachAverage == [4625, 4950])
check("runs, newest first", fans.runs.map(\.start) == [date(1100), date(1018), date(1000)])
check("a short stop stays in the run", fans.runs.last?.end == date(1007) && fans.runs.last?.minutes == 6)
check("a run's numbers", fans.runs.last?.fastest == 2400 && fans.runs.last?.hottest == 70 && Int(fans.runs.last?.average ?? 0) == 1866)
check("a run's app", fans.runs[1].topCPU == ActivityUse(name: "Xcode", value: 500))
check("speed bands", fans.bands.map(\.minutes) == [12, 4, 2, 1, 0, 3])
check("a band's heat and power", fans.bands[5].cpu == 100 && fans.bands[5].watts == 56 && fans.bands[4].cpu == nil)
check("bands add up", fans.bands.reduce(0) { $0 + $1.minutes } == fans.minutes)
check("apps only while the fans ran", fans.top[.cpu]?.contains { $0.name == "Notes" } == false && fans.top[.cpu]?.first?.name == "Xcode")
check("the short version names nothing", try history.fans(from: date(1000), to: date(1200))?.top.isEmpty == true)
check("each fan in the points", try history.points(from: date(1018), to: date(1020), bucket: 86_400 * 365).first?[.secondFan] == 5600)

print(failures == 0 ? "All \(checks) activity checks passed." : "\(failures) of \(checks) activity checks failed.")
exit(failures == 0 ? 0 : 1)
