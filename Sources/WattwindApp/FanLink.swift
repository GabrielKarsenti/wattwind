import Foundation
import FanKit

/// The app's side of the conversation with the fan helper. Used from one queue only.
final class FanLink: @unchecked Sendable {
    private let path: String
    private var socketFD: Int32 = -1
    private var holds = false
    init(path: String = FanWire.socketPath) { self.path = path }
    deinit { hangUp() }

    func hangUp() { if socketFD >= 0 { close(socketFD); socketFD = -1 }; holds = false }

    /// Nil means the helper didn't answer.
    func ask(_ request: FanWire.Request) -> String? {
        var answer = askOnce(request)
        if answer == nil {
            hangUp() // It may have quit since last time; launchd starts it again.
            answer = askOnce(request)
        }
        switch request {
        case .hold: holds = answer?.hasPrefix("ok") == true
        case .automatic: holds = false
        case .hello: break
        }
        if !holds { hangUp() } // Nothing to hold, so let the helper quit.
        return answer
    }

    private func askOnce(_ request: FanWire.Request) -> String? {
        guard socketFD >= 0 || dial() else { return nil }
        let bytes = Array(FanWire.encode(request).utf8)
        guard send(socketFD, bytes, bytes.count, 0) == bytes.count else { return nil }
        var answer: [UInt8] = [], byte: UInt8 = 0
        while answer.count < FanWire.longestLine, recv(socketFD, &byte, 1, 0) == 1 {
            if byte == 10 { return String(decoding: answer, as: UTF8.self) }
            answer.append(byte)
        }
        return nil
    }

    private func dial() -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        var on: Int32 = 1, patience = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let fits = withUnsafeMutableBytes(of: &address.sun_path) { room -> Bool in
            let text = Array(path.utf8) + [0]
            guard text.count <= room.count else { return false }
            room.copyBytes(from: text)
            return true
        }
        let joined = fits && withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
        if joined { socketFD = fd } else { close(fd) }
        return joined
    }
}
