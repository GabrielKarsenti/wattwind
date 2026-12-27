import Foundation
import AppKit
import WattwindCore

struct LiveAppPowerState {
    var apps: [LiveAppEnergyShare] = []
    var seconds: Int = 0
    var ready = false
}

/// Reads current cumulative kernel energy counters off the UI thread. No DB
/// history, CPU-share fallback, or allocation of whole-Mac watts is used.
actor LiveAppPowerSampler {
    private var previous: [LiveEnergyCounter] = []
    private var lastTime: (wall: Double, awake: Double)?
    private var names: [String: String] = [:]
    private struct Metadata { let path: String?; let checked: Double }
    private var metadata: [String: Metadata] = [:]
    private var lastResult = LiveAppPowerState()

    func reset() {
        previous.removeAll(keepingCapacity: true)
        lastTime = nil
        lastResult = .init()
    }

    func sample() -> LiveAppPowerState {
        let wall = Date().timeIntervalSince1970
        let awake = ProcessInfo.processInfo.systemUptime
        if let lastTime, wall - lastTime.wall < 5 { return lastResult }
        var current: [LiveEnergyCounter] = []
        var seenProcesses = Set<String>()
        var seenPaths = Set<String>()
        for pid in ProcessInfoReader.listAllPids() {
            guard let identity = ProcessInfoReader.identity(pid: pid) else { continue }
            let processID = "\(pid):\(identity.startTvSec):\(identity.startTvUsec)"
            seenProcesses.insert(processID)
            let appPath: String?
            if let cached = metadata[processID], awake - cached.checked < 300 { appPath = cached.path }
            else {
                if let executable = ProcessInfoReader.execPath(pid: pid), !executable.hasPrefix("/System/Library/"),
                   let end = executable.range(of: ".app/") {
                    appPath = String(executable[..<end.lowerBound]) + ".app"
                } else { appPath = nil }
                metadata[processID] = .init(path: appPath, checked: awake)
            }
            guard let path = appPath,
                  let usage = ProcessInfoReader.rusage(pid: pid), usage.rusageVersion >= 6 else { continue }
            seenPaths.insert(path)
            let name: String
            if let cached = names[path] { name = cached }
            else {
                let bundle = Bundle(path: path)
                name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                names[path] = name
            }
            current.append(.init(processID: processID,
                                 appPath: path, name: name, energy: usage.billedEnergy))
        }
        defer {
            previous = current
            lastTime = (wall, awake)
            names = names.filter { seenPaths.contains($0.key) }
            metadata = metadata.filter { seenProcesses.contains($0.key) }
        }
        guard let lastTime else { return .init() }
        let seconds = wall - lastTime.wall
        guard seconds >= 5, seconds <= 45, abs((awake - lastTime.awake) - seconds) <= 2 else { return .init() }
        lastResult = .init(apps: LiveAppEnergy.topFive(previous: previous, current: current),
                           seconds: Int(seconds.rounded()), ready: true)
        return lastResult
    }
}

import SwiftUI

struct LiveAppPowerRows: View {
    let state: LiveAppPowerState
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()
            Text(state.ready ? "Active apps · last \(state.seconds) seconds" : "Active apps · sampling now…")
                .font(.system(size: 12, weight: .semibold))
            ForEach(state.apps) { app in
                HStack(spacing: 8) {
                    Image(nsImage: IconCache.shared.icon(forAppPath: app.appPath))
                        .resizable().frame(width: 18, height: 18)
                    Text(app.name).font(.system(size: 12)).lineLimit(1)
                    GeometryReader { geometry in
                        Capsule().fill(Color.accentColor.opacity(0.7))
                            .frame(width: geometry.size.width * min(1, max(0, app.percent / 100)))
                    }.frame(maxWidth: 130).frame(height: 5)
                    Spacer(minLength: 0)
                    Text(app.percent < 0.1 ? "<0.1%" : String(format: "%.1f%%", app.percent))
                        .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .frame(width: 50, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
            if state.ready && state.apps.isEmpty {
                Text("No measurable app energy activity in this window.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Top 5 by share of recent recorded app energy. Estimates exclude screen and system power; percentages are not battery charge used.")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
