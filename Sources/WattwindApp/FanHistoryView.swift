import SwiftUI
import WattwindCore
import FanKit

enum FanText {
    static func rpm(_ v: Double) -> String { "\(Int(v.rounded()).formatted()) rpm" }
    static func band(_ band: FanBand) -> String {
        guard let to = band.to else { return "\(Int(band.from).formatted()) and up" }
        return band.from == 0 ? "Off" : band.from < 1000 ? "Under \(Int(to).formatted())" : "\(Int(band.from).formatted()) to \(Int(to - 1).formatted())"
    }
    /// "On 62% of the day"
    static func shareOnly(_ history: FanHistory) -> String {
        history.running == 0 ? "Stayed off" : "On \(ActivityText.percent((history.share ?? 0) * 100)) of the day"
    }
    /// "8 h 14 min, 62% of the time"
    static func share(_ history: FanHistory) -> String {
        history.running == 0 ? "They stayed off" : "\(ActivityText.minutes(history.running)), \(ActivityText.percent((history.share ?? 0) * 100)) of the time"
    }
}

/// What the fans did, from the collector's minutes. The controls are in the menu bar.
struct FanPage: View {
    static let runs = 40
    @EnvironmentObject var model: AppModel
    @ObservedObject var fans: FanController

    var body: some View {
        if let now = model.activity.now, let history = model.activity.fans {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header
                    figures(history)
                    VStack(alignment: .leading, spacing: 8) {
                        TrackHistory(tracks: tracks(history), now: now, snapshot: model.activity, height: 128)
                        if let note = note(history) { Text(note).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true) }
                    }
                    if history.running > 0 {
                        speeds(history)
                        apps(history)
                        runs(history)
                    }
                }
                .padding(24)
                .frame(maxWidth: 1240)
                .frame(maxWidth: .infinity)
            }
            .background(WindowVisibilityObserver { fans.watch("history", $0) })
        } else {
            VStack(spacing: 8) {
                Text(!model.activity.hasHistory ? "Loading…" : model.activity.now?[.fans] == nil ? "No fan readings yet" : "No fan readings in this time").font(.title2)
                if model.activity.hasHistory, model.activity.now?[.fans] == nil { Text(DaemonInstaller.isInstalled ? "They're recorded once a minute." : "Turn on background tracking in Settings to record them.") }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            let fastest = fans.fans.map(\.rpm).max() ?? 0
            Text(fans.fans.isEmpty ? "Fans" : fastest < 100 ? "The fans are off" : "Running at \(FanText.rpm(fastest))").font(.system(size: 26, weight: .semibold)).monospacedDigit()
            if !fans.fans.isEmpty {
                Text((fastest < 100 ? [] : fans.fans.count > 1 ? fans.fans.map { "\(fans.name(of: $0)) \(FanText.rpm($0.rpm))" } : [])
                    .joined(separator: ", ").appending(fastest < 100 || fans.fans.count < 2 ? "" : ". ") + controller).font(.system(size: 14)).monospacedDigit()
            }
        }
    }
    private var controller: String {
        fans.holding ? "Wattwind is setting them." : fans.setElsewhere ? "Another program is setting them." : "macOS controls them. You can change that from the menu bar."
    }

    private func figures(_ history: FanHistory) -> some View {
        HStack(alignment: .top, spacing: 44) {
            figure("Time running", ActivityText.minutes(history.running), "\(ActivityText.percent((history.share ?? 0) * 100)) of the recorded time")
            if let average = history.average { figure("Average while running", FanText.rpm(average), each(history)) }
            if let fastest = history.fastest, let at = history.fastestAt { figure("Fastest", FanText.rpm(fastest), ActivityText.time(at)) }
            if history.setByProgram > 0 { figure("Set by a program", ActivityText.minutes(history.setByProgram), "instead of by macOS") }
        }
    }
    private func figure(_ title: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 13, weight: .medium))
            Text(value).font(.system(size: 22, weight: .semibold)).monospacedDigit()
            if !detail.isEmpty { Text(detail).font(.system(size: 12)).monospacedDigit() }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
    private func each(_ history: FanHistory) -> String {
        guard fans.fans.count == 2, let left = history.eachAverage[0], let right = history.eachAverage[1] else { return "" }
        return "Left \(FanText.rpm(left)), right \(FanText.rpm(right))"
    }

    /// Minutes from before each fan was recorded have only the faster one.
    private func hasOldMinutes(_ history: FanHistory) -> Bool {
        model.activity.points.contains { $0[.fans] != nil && $0[.firstFan] == nil }
    }
    private func tracks(_ history: FanHistory) -> [ActivityTrack] {
        let two = fans.fans.count != 1, old = hasOldMinutes(history)
        var lines = [ActivityTrack.Line(metric: .firstFan, name: two ? "Left" : "", color: .activityFirst)]
        if two { lines.append(ActivityTrack.Line(metric: .secondFan, name: "Right", color: .activitySecond)) }
        if old { lines.append(ActivityTrack.Line(metric: .fans, name: two ? "Faster one, earlier" : "", color: two ? .secondary : .activityFirst, without: .firstFan)) }
        return [
            ActivityTrack(title: "Speed", lines: lines, scale: .fits(2000), label: FanText.rpm),
            ActivityTrack(title: "Heat", lines: [.init(metric: .cpuHottest, name: "CPU", color: .activityFirst), .init(metric: .gpuTemperature, name: "GPU", color: .activitySecond)],
                          scale: .fixed(20, 120), label: fans.label)
        ]
    }
    private func note(_ history: FanHistory) -> String? {
        guard fans.fans.count != 1, hasOldMinutes(history) else { return nil }
        guard let since = history.eachSince else { return "The gray line is the faster of the two fans." }
        return "The gray line is the faster of the two fans. Each one has been recorded since \(ActivityText.time(since))."
    }

    private func speeds(_ history: FanHistory) -> some View {
        let most = Double(max(1, history.bands.map(\.minutes).max() ?? 1))
        return VStack(alignment: .leading, spacing: 10) {
            Text("Time at each speed").font(.system(size: 17, weight: .semibold))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 24, verticalSpacing: 7) {
                GridRow {
                    Text("Speed in rpm")
                    Text("Time").gridCellColumns(2)
                    Text("Hottest part of the CPU").gridColumnAlignment(.trailing)
                    Text("Power").gridColumnAlignment(.trailing)
                }
                .font(.system(size: 12, weight: .semibold))
                Divider()
                ForEach(history.bands) { band in
                    GridRow {
                        Text(FanText.band(band))
                        UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4).fill(Color.activityFirst)
                            .frame(width: band.minutes == 0 ? 0 : max(2, 260 * Double(band.minutes) / most), height: 12)
                            .frame(width: 260, alignment: .leading)
                            .accessibilityHidden(true)
                        Text(band.minutes == 0 ? "None" : ActivityText.minutes(band.minutes)).gridColumnAlignment(.trailing)
                        Text(band.cpu.map(fans.label) ?? "–")
                        Text(band.watts.map { String(format: "%.0f W", $0) } ?? "–")
                    }
                    .font(.system(size: 13)).monospacedDigit()
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            Text("Temperature and power are averages over that time. The speed is the faster fan's.").font(.system(size: 12))
        }
    }

    private func apps(_ history: FanHistory) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Using the most while the fans ran").font(.system(size: 17, weight: .semibold))
            UseLists(lists: history.top, kinds: [.cpu, .gpu, .power])
        }
    }

    private func runs(_ history: FanHistory) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(history.runs.count == 1 ? "They ran once" : "They ran \(history.runs.count) times").font(.system(size: 17, weight: .semibold))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 24, verticalSpacing: 7) {
                GridRow {
                    Text("When"); Text("Running").gridColumnAlignment(.trailing); Text("Average").gridColumnAlignment(.trailing)
                    Text("Fastest").gridColumnAlignment(.trailing); Text("Hottest CPU").gridColumnAlignment(.trailing); Text("Most CPU")
                }
                .font(.system(size: 12, weight: .semibold))
                Divider()
                ForEach(history.runs.prefix(Self.runs)) { run in
                    GridRow {
                        Text(ActivityText.span(run.start, run.end))
                        Text(ActivityText.minutes(run.minutes))
                        Text(FanText.rpm(run.average))
                        Text(FanText.rpm(run.fastest))
                        Text(run.hottest.map(fans.label) ?? "–")
                        Text(run.topCPU.map { "\($0.name), \(ActivityKind.cpu.label($0.value))" } ?? "–").lineLimit(1)
                    }
                    .font(.system(size: 13)).monospacedDigit()
                }
            }
            if history.runs.count > Self.runs { Text("Showing the latest \(Self.runs).").font(.system(size: 12)) }
            Text("Stops of under 5 minutes count as the same run.").font(.system(size: 12))
        }
    }
}

/// The last 24 hours in the dropdown.
struct FanLately: View {
    let history: FanHistory
    let points: [ActivityPoint]
    let top: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Last 24 hours").font(.system(size: 12, weight: .semibold))
            if history.running > 0 {
                Canvas { context, size in
                    guard let last = points.last?.date else { return }
                    let start = last.addingTimeInterval(-86_400)
                    func x(_ date: Date) -> CGFloat { size.width * date.timeIntervalSince(start) / 86_400 }
                    context.fill(Path(CGRect(x: 0, y: size.height - 1, width: size.width, height: 1)), with: .color(.primary.opacity(0.18)))
                    for point in points {
                        guard let rpm = point[.fans], rpm >= 50 else { continue }
                        let height = max(2, (size.height - 1) * min(1, rpm / top))
                        context.fill(Path(CGRect(x: x(point.date), y: size.height - 1 - height, width: max(1, size.width / 144), height: height)), with: .color(.activityFirst))
                    }
                }
                .frame(height: 34)
                .accessibilityHidden(true)
                HStack { Text("24 hours ago"); Spacer(); Text("Now") }.font(.system(size: 11)).foregroundStyle(.secondary)
            }
            line("Running", FanText.share(history))
            if let average = history.average { line("Average", FanText.rpm(average)) }
            if let fastest = history.fastest, let at = history.fastestAt { line("Fastest", "\(FanText.rpm(fastest)) at \(at.formatted(date: .omitted, time: .shortened))") }
        }
    }
    private func line(_ title: String, _ value: String) -> some View {
        HStack { Text(title); Spacer(minLength: 12); Text(value).monospacedDigit() }.accessibilityElement(children: .combine)
    }
}
