// The only part of Wattwind that runs as root. launchd starts it when the app
// connects, and it quits by itself soon after the app is gone. It can do two
// things: hold a fan inside the range the Mac reports, or give it back to macOS.
import Foundation
#if canImport(FanKit)
import FanKit
import CFanHardware
#endif

nonisolated(unsafe) var stopping: sig_atomic_t = 0
signal(SIGPIPE, SIG_IGN)
for name in [SIGTERM, SIGINT, SIGHUP] { signal(name) { _ in stopping = 1 } }

func seconds() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9 }

/// Whoever is sitting at the Mac owns /dev/console.
func isAllowed(_ client: Int32) -> Bool {
    var user: uid_t = 0, group: gid_t = 0, console = stat()
    guard getpeereid(client, &user, &group) == 0 else { return false }
    return user == 0 || (stat("/dev/console", &console) == 0 && console.st_uid == user)
}

func say(_ text: String, to client: Int32) {
    let bytes = Array((text + "\n").utf8)
    _ = send(client, bytes, bytes.count, MSG_DONTWAIT)
}

#if PRETEND_FANS
let hardware: FanHardware? = PretendFans()
#else
let hardware: FanHardware? = MacFanHardware()
#endif
guard let hardware else { fputs("No fan controller found\n", stderr); exit(1) }

var doors = [Int32](repeating: -1, count: 4)
let opened = mb_launchd_sockets("Listener", &doors, 4)
guard opened > 0 else { fputs("Only launchd can start this\n", stderr); exit(1) }
doors = Array(doors.prefix(Int(opened)))

let keeper = FanKeeper(hardware)
var clients: [Int32: [UInt8]] = [:]
var lastTick = seconds(), alone = seconds()

func drop(_ client: Int32) {
    keeper.left(client)
    close(client)
    clients[client] = nil
    if clients.isEmpty { alone = seconds() }
}

while stopping == 0 {
    var waiting = (doors + clients.keys).map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
    let ready = poll(&waiting, nfds_t(waiting.count), 1000)
    let now = seconds()
    if now - lastTick >= 1 { keeper.tick(now: now); lastTick = now }
    if ready <= 0 {
        if clients.isEmpty && now - alone > 15 { break }
        continue
    }
    for item in waiting where item.revents != 0 {
        if doors.contains(item.fd) {
            let client = accept(item.fd, nil, nil)
            guard client >= 0 else { continue }
            if clients.count < 8 && isAllowed(client) { clients[client] = [] } else { close(client) }
            continue
        }
        var chunk = [UInt8](repeating: 0, count: FanWire.longestLine)
        let count = recv(item.fd, &chunk, chunk.count, MSG_DONTWAIT)
        if count < 0 && (errno == EAGAIN || errno == EINTR) { continue }
        guard count > 0, isAllowed(item.fd) else { drop(item.fd); continue }
        var text = (clients[item.fd] ?? []) + chunk.prefix(count)
        while let end = text.firstIndex(of: 10) {
            let line = String(decoding: text[..<end], as: UTF8.self)
            text.removeSubrange(...end)
            say(keeper.answer(line, from: item.fd, now: now), to: item.fd)
        }
        if text.count > FanWire.longestLine { drop(item.fd) } else { clients[item.fd] = text }
    }
}
keeper.giveBack()
