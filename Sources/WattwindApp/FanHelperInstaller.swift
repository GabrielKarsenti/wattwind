import Foundation
import FanKit

/// Adds and removes the helper through macOS's own administrator prompt.
/// Wattwind never sees the password.
enum FanHelperInstaller {
    static let program = "/Library/PrivilegedHelperTools/\(FanWire.label)"
    static let job = "/Library/LaunchDaemons/\(FanWire.label).plist"
    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: program) && FileManager.default.fileExists(atPath: job)
    }

    enum Outcome: Equatable { case done, cancelled, failed(String) }

    static func install() async -> Outcome {
        guard let folder = Bundle.main.resourcePath else { return .failed("The app is incomplete.") }
        let helper = folder + "/wattwind-fan-helper", plist = folder + "/\(FanWire.label).plist"
        guard FileManager.default.fileExists(atPath: helper), FileManager.default.fileExists(atPath: plist) else {
            return .failed("This copy of Wattwind doesn't include the fan helper.")
        }
        return await run("""
        set -e
        /bin/launchctl bootout system/\(FanWire.label) 2>/dev/null || true
        /bin/mkdir -p /Library/PrivilegedHelperTools
        /usr/bin/install -o root -g wheel -m 755 \(quoted(helper)) \(quoted(program))
        /usr/bin/install -o root -g wheel -m 644 \(quoted(plist)) \(quoted(job))
        for try in 1 2 3 4 5; do
          /bin/launchctl bootstrap system \(quoted(job)) && exit 0
          /bin/sleep 1
        done
        exit 1
        """, reason: "Wattwind wants to add a small helper that sets fan speeds.")
    }

    static func remove() async -> Outcome {
        await run("""
        /bin/launchctl bootout system/\(FanWire.label) 2>/dev/null || true
        /bin/rm -f \(quoted(program)) \(quoted(job))
        """, reason: "Wattwind wants to remove its fan helper.")
    }

    static func quoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func run(_ script: String, reason: String) async -> Outcome {
        await Task.detached {
            let process = Process(), errors = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", "on run argv",
                                 "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
                                 "-e", "end run", script, reason]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errors
            do { try process.run() } catch { return .failed(error.localizedDescription) }
            let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            if process.terminationStatus == 0 { return .done }
            return text.contains("-128") ? .cancelled : .failed(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }.value
    }
}
