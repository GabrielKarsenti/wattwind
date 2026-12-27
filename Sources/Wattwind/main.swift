import ArgumentParser
import Foundation
import WattwindCore

struct WattwindCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "wattwind",
        abstract: "macOS per-app battery & energy tracker",
        subcommands: [
            DaemonCommand.self,
            SampleCommand.self,
            TopCommand.self,
            AppCommand.self,
            TimelineCommand.self,
            ExportCommand.self,
            StatsCommand.self,
            PruneCommand.self,
            CalibrateCommand.self,
            ActivityCommand.self
        ]
    )
}

// MARK: - Helpers

enum DurationParser {
    /// "24h", "7d", "30m", "5m" → saniye
    static func parse(_ s: String) throws -> Int64 {
        guard let last = s.last else { throw ValidationError("empty duration") }
        let unit = last
        let numStr = String(s.dropLast())
        guard let num = Int64(numStr) else { throw ValidationError("bad duration: \(s)") }
        switch unit {
        case "s": return num
        case "m": return num * 60
        case "h": return num * 3600
        case "d": return num * 86400
        default: throw ValidationError("unknown duration unit: \(unit)")
        }
    }
}

func openDatabase() throws -> Database {
    // WATTWIND_DATA points a test at its own file.
    if let path = ProcessInfo.processInfo.environment["WATTWIND_DATA"], !path.isEmpty { return try Database(path: path) }
    return try Database(path: Database.defaultPath())
}

WattwindCLI.main()
