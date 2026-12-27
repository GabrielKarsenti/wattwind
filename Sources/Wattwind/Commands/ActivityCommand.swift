import ArgumentParser
import Foundation
import WattwindCore

struct ActivityCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "activity",
        abstract: "The record of what the whole Mac was doing",
        subcommands: [Log.self, Import.self]
    )

    struct Log: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Keep Markdown pages about now and each day in a folder, updated every 5 minutes"
        )
        @Argument(help: "An existing folder. Without one, shows the current folder.")
        var folder: String?
        @Flag(help: "Stop writing the pages. The ones already there stay.")
        var off = false

        func run() throws {
            let db = try openDatabase()
            if off {
                try db.setMeta(key: Sampler.logFolderKey, value: "")
            } else if let folder {
                let url = URL(fileURLWithPath: folder).standardizedFileURL
                var isFolder: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else {
                    throw ValidationError("There is no folder at \(url.path)")
                }
                try db.setMeta(key: Sampler.logFolderKey, value: url.path)
            }
            let now = db.meta(key: Sampler.logFolderKey) ?? ""
            print(now.isEmpty ? "No log pages are written." : "Log pages go to \(now)")
        }
    }

    struct Import: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Add the raw-<day>.tsv files of the stand-alone Mac Activity tracker"
        )
        @Argument(help: "The folder with the files")
        var folder: String

        func run() throws {
            for (file, added) in try Sampler.importReadings(from: URL(fileURLWithPath: folder), into: openDatabase()) {
                print("\(file): \(added) minutes added")
            }
        }
    }
}
