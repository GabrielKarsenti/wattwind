import SwiftUI
import AppKit
import WattwindCore

/// Everything the app shows about the whole Mac, read from the collector's minutes.
struct ActivitySnapshot {
    var now: ActivityNow?
    var today = ActivityOverload()
    var range: TimeRange = .h24
    var points: [ActivityPoint] = []
    var top: [ActivityKind: [ActivityUse]] = [:]
    var overload = ActivityOverload()
    var fans: FanHistory?
    /// The chosen time has been read, not only the latest minute.
    var hasHistory = false
    /// The last 24 hours, for the dropdown.
    var fansLately: FanHistory?
    var fanLine: [ActivityPoint] = []
}

// MARK: - Words

extension ActivityLevel {
    var word: String { ["Running normally", "Busy", "Overloaded"][rawValue] }
    var symbol: String { ["checkmark.circle.fill", "gauge.with.dots.needle.67percent", "exclamationmark.triangle.fill"][rawValue] }
    var color: Color { [Color.activity(0x0A8A1C, 0x0AAC23), Color.activity(0xB06A00, 0xFBB315), Color.activity(0xD22F30, 0xEB6263)][rawValue] }
}

extension ActivityNow {
    /// The collector writes once a minute, so an old reading means it is off or the Mac slept.
    var isOld: Bool { Date().timeIntervalSince(date) > 200 }
}

extension ActivityKind {
    var title: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .gpu: "GPU"
        case .power: "Power"
        case .disk: "Disk"
        case .network: "Network"
        }
    }
    func label(_ value: Double) -> String {
        switch self {
        case .cpu, .gpu: ActivityText.percent(value, digits: value < 10 ? 1 : 0)
        case .memory: ActivityText.gigabytes(value)
        case .power: String(format: value < 10 ? "%.2f W" : "%.0f W", value)
        case .disk, .network: ActivityText.speed(value)
        }
    }
}

enum ActivityText {
    static func percent(_ v: Double, digits: Int = 0) -> String { String(format: "%.\(digits)f%%", v) }
    static func gigabytes(_ megabytes: Double) -> String { String(format: "%.1f GB", megabytes / 1024).replacingOccurrences(of: ".0 GB", with: " GB") }
    static func speed(_ v: Double) -> String { v < 0.005 ? "0 MB/s" : String(format: v < 0.1 ? "%.2f MB/s" : v < 10 ? "%.1f MB/s" : "%.0f MB/s", v) }
    static func heat(_ v: Double) -> String { v < 1 ? "Normal" : v < 2 ? "Warm" : v < 3 ? "Hot, slowed down" : "Very hot" }
    static func minutes(_ m: Int) -> String { m < 60 ? "\(m) min" : m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min" }
    static func running(_ now: ActivityNow) -> String {
        let claude = Int(now[.claudeSessions] ?? 0), simulators = Int(now[.simulators] ?? 0)
        let builds = now.buildNames.isEmpty ? "no builds" : "builds: " + now.buildNames.joined(separator: ", ")
        return "\(claude) Claude session\(claude == 1 ? "" : "s"), \(simulators) simulator\(simulators == 1 ? "" : "s"), \(builds)"
    }
    static func overloads(_ o: ActivityOverload) -> String {
        o.spells.isEmpty ? "Not overloaded" : "Overloaded \(o.spells.count == 1 ? "once" : "\(o.spells.count) times"), \(minutes(o.minutes)) in all"
    }
    static func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
    static func span(_ from: Date, _ to: Date) -> String {
        let day = Calendar.current.isDateInToday(from) ? "" : from.formatted(.dateTime.month(.abbreviated).day()) + ", "
        let start = from.formatted(date: .omitted, time: .shortened), end = to.formatted(date: .omitted, time: .shortened)
        return start == end ? day + start : "\(day)\(start) to \(end)"
    }
}

extension Color {
    static func activity(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
    static let activityFirst = activity(0x257DE0, 0x338CED)
    static let activitySecond = activity(0xF47230, 0xE76624)
}

// MARK: - Tracks

/// One row of the history: what it is now, and its line over time.
struct ActivityTrack: Identifiable {
    struct Line {
        let metric: ActivityMetric
        let name: String
        let color: Color
        /// Only drawn where this other number is missing.
        var without: ActivityMetric?
        func value(_ point: ActivityPoint) -> Double? { without.flatMap { point[$0] } == nil ? point[metric] : nil }
    }
    enum Scale { case fixed(Double, Double), fits(Double) }
    let title: String
    let lines: [Line]
    let scale: Scale
    let label: (Double) -> String
    var detail: (ActivityNow) -> String = { _ in "" }
    var id: String { title }

    static func all(temperature: @escaping (Double) -> String) -> [ActivityTrack] {
        func one(_ metric: ActivityMetric) -> [Line] { [Line(metric: metric, name: "", color: .activityFirst)] }
        func two(_ a: ActivityMetric, _ an: String, _ b: ActivityMetric, _ bn: String) -> [Line] {
            [Line(metric: a, name: an, color: .activityFirst), Line(metric: b, name: bn, color: .activitySecond)]
        }
        func list(_ parts: (String, String?)...) -> String {
            parts.compactMap { name, value in value.map { name.isEmpty ? $0 : "\(name) \($0)" } }.joined(separator: ", ")
        }
        let percent: (Double) -> String = { ActivityText.percent($0) }
        return [
            ActivityTrack(title: "Load", lines: one(.load1), scale: .fits(10), label: { String(format: "%.0f", $0) }) {
                list(("", $0[.load5].map { String(format: "%.0f over 5 min", $0) }), ("", $0[.load15].map { String(format: "%.0f over 15 min", $0) }),
                     ("", $0[.processes].map { String(format: "%.0f programs", $0) }))
            },
            ActivityTrack(title: "CPU", lines: one(.cpu), scale: .fixed(0, 100), label: percent) {
                list(("Fast cores", $0[.fastCores].map(percent)), ("efficiency cores", $0[.efficiencyCores].map(percent)))
            },
            ActivityTrack(title: "GPU", lines: one(.gpu), scale: .fixed(0, 100), label: percent) {
                list(("", $0[.gpuMemory].map { ActivityText.gigabytes($0) + " of memory" }), ("", $0[.gpuWatts].map { String(format: "%.1f W", $0) }))
            },
            ActivityTrack(title: "Memory free", lines: one(.memoryFree), scale: .fixed(0, 100), label: percent) {
                list(("Apps", $0[.appMemory].map(ActivityText.gigabytes)), ("system", $0[.systemMemory].map(ActivityText.gigabytes)),
                     ("compressed", $0[.compressed].map(ActivityText.gigabytes)), ("cached", $0[.cached].map(ActivityText.gigabytes)))
            },
            ActivityTrack(title: "Swap", lines: one(.swap), scale: .fits(1024), label: ActivityText.gigabytes) {
                list(("Reading", $0[.swapIn].map(ActivityText.speed)), ("writing", $0[.swapOut].map(ActivityText.speed)))
            },
            ActivityTrack(title: "Heat", lines: two(.cpuHottest, "CPU", .gpuTemperature, "GPU"), scale: .fixed(20, 120), label: temperature) {
                list(("", $0[.heat].map(ActivityText.heat)), ("SSD", $0[.ssdTemperature].map(temperature)), ("battery", $0[.batteryTemperature].map(temperature)))
            },
            ActivityTrack(title: "Fans", lines: one(.fans), scale: .fits(2000), label: { String(format: "%.0f rpm", $0) }),
            ActivityTrack(title: "Power", lines: one(.watts), scale: .fits(20), label: { String(format: "%.0f W", $0) }) {
                list((($0[.pluggedIn] ?? 0) > 0 ? "Plugged in, battery" : "On battery,", $0[.battery].map(percent)))
            },
            ActivityTrack(title: "Network", lines: two(.networkIn, "Down", .networkOut, "Up"), scale: .fits(0.5), label: ActivityText.speed),
            ActivityTrack(title: "Disk", lines: two(.diskRead, "Read", .diskWrite, "Written"), scale: .fits(5), label: ActivityText.speed) {
                list(("", $0[.diskFree].map { String(format: "%.0f GB free", $0) }))
            }
        ]
    }

    /// The top of the scale is a round number a little above the highest point.
    func bounds(_ points: [ActivityPoint]) -> (Double, Double) {
        switch scale {
        case let .fixed(low, high): return (low, high)
        case let .fits(least):
            let highest = max(least, points.flatMap { p in lines.compactMap { p[$0.metric] } }.max() ?? 0)
            // Swap is kept in MB and shown in GB.
            let unit = least == 1024 ? 1024.0 : 1, value = highest / unit
            let power = pow(10, floor(log10(value)))
            let step = [1, 1.5, 2, 3, 4, 5, 6, 8, 10].first { $0 * power >= value * 0.9999 } ?? 10
            return (0, step * power * unit)
        }
    }
}

private struct ActivityTime {
    let start: Date, end: Date, bucket: Double
    var span: Double { max(60, end.timeIntervalSince(start)) }
    func x(_ date: Date, _ width: CGFloat) -> CGFloat { CGFloat(date.timeIntervalSince(start) / span) * width }

    func ticks(_ width: CGFloat) -> [Date] {
        let steps: [Double] = [300, 600, 900, 1800, 3600, 7200, 10_800, 14_400, 21_600, 43_200, 86_400, 172_800, 432_000]
        let step = steps.first { span / $0 <= Double(max(2, width / 90)) } ?? 864_000
        let offset = Double(TimeZone.current.secondsFromGMT(for: start))
        var tick = ((start.timeIntervalSince1970 + offset) / step).rounded(.up) * step - offset
        var ticks: [Date] = []
        while tick <= end.timeIntervalSince1970 { ticks.append(Date(timeIntervalSince1970: tick)); tick += step }
        return ticks
    }
    func label(_ date: Date) -> String {
        if span <= 86_400 * 1.5 { return date.formatted(date: .omitted, time: .shortened) }
        return Calendar.current.component(.hour, from: date) == 0 ? date.formatted(.dateTime.month(.abbreviated).day())
            : date.formatted(.dateTime.weekday(.abbreviated).hour())
    }
}

private struct TrackPlot: View {
    let track: ActivityTrack
    let points: [ActivityPoint]
    let spells: [ActivitySpell]
    let time: ActivityTime
    let bounds: (Double, Double)

    var body: some View {
        Canvas { context, size in
            let inset: CGFloat = 5, height = size.height - inset * 2
            func y(_ value: Double) -> CGFloat {
                inset + height * (1 - CGFloat((min(max(value, bounds.0), bounds.1) - bounds.0) / (bounds.1 - bounds.0)))
            }
            for spell in spells {
                let left = time.x(spell.start, size.width), right = time.x(spell.end, size.width)
                context.fill(Path(CGRect(x: left, y: 0, width: max(2, right - left), height: size.height)), with: .color(ActivityLevel.overloaded.color.opacity(0.13)))
            }
            for tick in time.ticks(size.width) {
                let x = time.x(tick, size.width)
                context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) }, with: .color(.primary.opacity(0.07)))
            }
            for line in track.lines.reversed() {
                var path = Path(), last: Date?
                for point in points {
                    guard let value = line.value(point) else { continue }
                    let at = CGPoint(x: time.x(point.date, size.width), y: y(value))
                    // A break in the readings is a break in the line.
                    if let last, point.date.timeIntervalSince(last) <= max(600, time.bucket * 2.5) { path.addLine(to: at) } else {
                        path.move(to: at)
                        path.addLine(to: CGPoint(x: at.x + 0.5, y: at.y))
                    }
                    last = point.date
                }
                context.stroke(path, with: .color(line.color), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

/// The rows of a history, with one time axis and one line that follows the pointer.
struct TrackHistory: View {
    let tracks: [ActivityTrack]
    let now: ActivityNow
    let snapshot: ActivitySnapshot
    var height: CGFloat = 74
    @State private var pointer: CGFloat?
    @State private var plotWidth: CGFloat = 600
    private let labelWidth: CGFloat = 232, scaleWidth: CGFloat = 62

    @ViewBuilder var body: some View {
        let points = snapshot.points
        if let first = points.first, let last = points.last {
            let time = ActivityTime(start: first.date, end: max(last.date, first.date.addingTimeInterval(60)), bucket: Double(snapshot.range.bucketSeconds))
            let picked = pointer.flatMap { x in
                let date = time.start.addingTimeInterval(Double(x / max(1, plotWidth)) * time.span)
                return points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(picked.map { ActivityText.time($0.date) } ?? (now.isOld ? ActivityText.time(now.date) : "Now")).font(.system(size: 14, weight: .semibold)).monospacedDigit()
                        .frame(width: labelWidth, alignment: .leading)
                    if !snapshot.overload.spells.isEmpty {
                        RoundedRectangle(cornerRadius: 2).fill(ActivityLevel.overloaded.color.opacity(0.3)).frame(width: 14, height: 10)
                        Text("Overloaded").font(.system(size: 12))
                    }
                    Spacer()
                }
                .padding(.bottom, 8)
                ForEach(tracks) { track in
                    let bounds = track.bounds(points)
                    Divider()
                    HStack(spacing: 0) {
                        reading(track, now, picked).frame(width: labelWidth, alignment: .leading)
                        TrackPlot(track: track, points: points, spells: snapshot.overload.spells, time: time, bounds: bounds)
                        VStack(alignment: .leading) {
                            Text(track.label(bounds.1))
                            Spacer()
                            Text(track.label(bounds.0))
                        }
                        .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                        .padding(.leading, 6).frame(width: scaleWidth, alignment: .leading)
                    }
                    .frame(height: height)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(summary(track, now, points))
                }
                Divider()
                timeAxis(time).padding(.leading, labelWidth).padding(.trailing, scaleWidth)
            }
            .overlay(alignment: .topLeading) { crosshair(time, picked).padding(.leading, labelWidth).padding(.trailing, scaleWidth) }
        } else {
            Text(snapshot.hasHistory ? "No readings in this time." : "Loading…")
        }
    }

    private func reading(_ track: ActivityTrack, _ now: ActivityNow, _ picked: ActivityPoint?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            let layout = track.lines.count == 1 ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            layout {
                Text(track.title).font(.system(size: 13, weight: .medium)).fixedSize()
                (track.lines.count > 2 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))) { ForEach(track.lines, id: \.metric) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if !line.name.isEmpty {
                            Circle().fill(line.color).frame(width: 7, height: 7)
                            Text(line.name).font(.system(size: 11))
                        }
                        Text((picked.map(line.value) ?? (line.without == nil ? now[line.metric] : nil)).map(track.label) ?? "–")
                            .font(.system(size: track.lines.count == 1 ? 15 : 12, weight: .semibold)).monospacedDigit()
                    }
                    .fixedSize()
                } }
            }
            if picked == nil {
                let detail = track.detail(now)
                if !detail.isEmpty { Text(detail).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .padding(.trailing, 12)
    }

    private func summary(_ track: ActivityTrack, _ now: ActivityNow, _ points: [ActivityPoint]) -> String {
        track.lines.map { line in
            let values = points.compactMap(line.value)
            let name = [track.title, line.name].filter { !$0.isEmpty }.joined(separator: " ")
            guard let high = values.max() else { return "\(name), no readings" }
            let average = values.reduce(0, +) / Double(values.count)
            return "\(name), now \(now[line.metric].map(track.label) ?? "no reading"), average \(track.label(average)), highest \(track.label(high))"
        }.joined(separator: ". ")
    }

    private func timeAxis(_ time: ActivityTime) -> some View {
        GeometryReader { area in
            ForEach(time.ticks(area.size.width), id: \.self) { tick in
                let x = time.x(tick, area.size.width)
                if x > 24, x < area.size.width - 24 {
                    Text(time.label(tick)).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                        .position(x: x, y: 11)
                }
            }
        }
        .frame(height: 22)
    }

    private func crosshair(_ time: ActivityTime, _ picked: ActivityPoint?) -> some View {
        GeometryReader { area in
            Color.clear.contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case let .active(at) = phase { pointer = at.x } else { pointer = nil }
                }
                .onChange(of: area.size.width, initial: true) { plotWidth = $1 }
            if let picked {
                Rectangle().fill(Color.primary.opacity(0.55)).frame(width: 1, height: max(0, area.size.height - 46))
                    .offset(x: time.x(picked.date, area.size.width), y: 24).allowsHitTesting(false)
            }
        }
    }
}

// MARK: - Page

struct ActivityView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var fans: FanController
    @State private var showsNow = true

    var body: some View {
        if let now = model.activity.now {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header(now)
                    TrackHistory(tracks: ActivityTrack.all(temperature: fans.label), now: now, snapshot: model.activity)
                    apps(now)
                    overloads
                }
                .padding(24)
                .frame(maxWidth: 1240)
                .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: 8) {
                Text("No activity yet").font(.title2)
                Text(DaemonInstaller.isInstalled ? "The first reading comes within a minute." : "Turn on background tracking in Settings to record it.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func header(_ now: ActivityNow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if now.isOld {
                Text("No reading since \(ActivityText.time(now.date))").font(.system(size: 26, weight: .semibold))
                Text(DaemonInstaller.isInstalled ? "The Mac was asleep, or the collector has stopped. The next reading comes within a minute." : "Background tracking is off. Turn it on in Settings.")
                    .font(.system(size: 14))
            } else {
                HStack(spacing: 8) {
                    Image(systemName: now.level.symbol).foregroundStyle(now.level.color).accessibilityHidden(true)
                    Text(now.level.word)
                }
                .font(.system(size: 26, weight: .semibold))
                Text("At \(ActivityText.time(now.date)). \(ActivityText.running(now))").font(.system(size: 14))
            }
        }
    }

    private func apps(_ now: ActivityNow) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Text("Using the most").font(.system(size: 17, weight: .semibold))
                Picker("Using the most", selection: $showsNow) {
                    Text("Now").tag(true)
                    Text("Average, \(model.activity.range.displayKey.lowercased())").tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            let lists = showsNow ? now.top : model.activity.top
            UseLists(lists: lists, kinds: ActivityKind.allCases)
        }
    }

    private var overloads: some View {
        let overload = model.activity.overload
        return VStack(alignment: .leading, spacing: 10) {
            Text(ActivityText.overloads(overload)).font(.system(size: 17, weight: .semibold))
            if !overload.spells.isEmpty {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 24, verticalSpacing: 7) {
                    GridRow {
                        Text("When"); Text("Highest load").gridColumnAlignment(.trailing); Text("Least memory free").gridColumnAlignment(.trailing)
                        Text("Most CPU"); Text("Most memory")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    Divider()
                    ForEach(overload.spells.prefix(40)) { spell in
                        GridRow {
                            Text(ActivityText.span(spell.start, spell.end)).monospacedDigit()
                            Text(String(format: "%.0f", spell.peakLoad)).monospacedDigit()
                            Text("\(spell.lowestMemoryFree)%").monospacedDigit()
                            Text(spell.topCPU.map { "\($0.name), \(ActivityKind.cpu.label($0.value))" } ?? "–").lineLimit(1)
                            Text(spell.topMemory.map { "\($0.name), \(ActivityKind.memory.label($0.value))" } ?? "–").lineLimit(1)
                        }
                        .font(.system(size: 13))
                    }
                }
                if overload.spells.count > 40 { Text("Showing the latest 40.").font(.system(size: 12)) }
            }
            Text("Overloaded means the load stayed above \(5 * ProcessInfo.processInfo.processorCount) on this Mac's \(ProcessInfo.processInfo.processorCount) cores, or 15% or less of its memory was free.")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The apps that used the most, one list for each kind.
struct UseLists: View {
    let lists: [ActivityKind: [ActivityUse]]
    let kinds: [ActivityKind]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 32, alignment: .top)], alignment: .leading, spacing: 20) {
            ForEach(kinds) { kind in
                VStack(alignment: .leading, spacing: 5) {
                    Text(kind.title).font(.system(size: 13, weight: .semibold))
                    Divider()
                    let uses = (lists[kind] ?? []).filter { $0.value > 0 }.prefix(6)
                    if uses.isEmpty { Text("No reading").font(.system(size: 13)) }
                    ForEach(uses) { use in
                        HStack {
                            Text(use.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 12)
                            Text(kind.label(use.value)).monospacedDigit().fixedSize()
                        }
                        .font(.system(size: 13))
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

/// The short version in the menu bar.
struct ActivityRows: View {
    let snapshot: ActivitySnapshot
    let temperature: (Double) -> String

    var body: some View {
        if let now = snapshot.now {
            VStack(alignment: .leading, spacing: 3) {
                row("Load", now[.load1].map { String(format: "%.0f", $0) })
                row("CPU", now[.cpu].map { ActivityText.percent($0) })
                row("GPU", now[.gpu].map { ActivityText.percent($0) })
                row("Memory free", now[.memoryFree].map { ActivityText.percent($0) })
                row("Swap", now[.swap].map(ActivityText.gigabytes))
                row("Heat", [now[.heat].map(ActivityText.heat), now[.cpuHottest].map(temperature)].compactMap { $0 }.joined(separator: ", "))
                row("Network", pair(now[.networkIn], "down", now[.networkOut], "up"))
                row("Disk", pair(now[.diskRead], "read", now[.diskWrite], "written"))
                Text("Using the most").font(.system(size: 12, weight: .semibold)).padding(.top, 6)
                ForEach([ActivityKind.cpu, .memory, .gpu, .power]) { kind in
                    row(kind.title, now.top[kind]?.first.map { "\($0.name), \(kind.label($0.value))" })
                }
                Text(ActivityText.running(now)).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                Text("\(ActivityText.overloads(snapshot.today)) today").fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text("The first reading comes within a minute.")
        }
    }

    private func pair(_ a: Double?, _ an: String, _ b: Double?, _ bn: String) -> String? {
        guard let a, let b else { return nil }
        return "\(ActivityText.speed(a)) \(an), \(ActivityText.speed(b)) \(bn)"
    }

    private func row(_ title: String, _ value: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer(minLength: 12)
            Text(value ?? "–").monospacedDigit().lineLimit(1).truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }
}
