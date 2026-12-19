import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// The daemon's Unix socket, as the chat page uses it: the first line says what the client came for, then each line
/// is one JSON value.
public struct Daemon: Sendable {
    public let path: String

    public init(path: String) {
        self.path = path
    }

    public enum Failure: Error {
        case unreachable
        case bad
    }

    /// One question, one answer.
    public func ask(_ hello: [String: Any]) async throws -> Any {
        let line = try JSONSerialization.data(withJSONObject: hello)
        let path = path
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global().async {
                do {
                    let fd = try Self.connect(path)
                    defer { close(fd) }
                    var timeout = timeval(tv_sec: 15, tv_usec: 0)
                    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                    guard Self.send(fd, line + Data([10])) else { throw Failure.unreachable }
                    var reader = LineReader(fd: fd)
                    guard let answer = reader.next(), let value = try? JSONSerialization.jsonObject(with: answer) else {
                        throw Failure.bad
                    }
                    done.resume(returning: value)
                } catch {
                    done.resume(throwing: error)
                }
            }
        }
    }

    /// Follows a stream (`watch` or `attach`) on a thread of its own, for as long as the process lives: each line goes
    /// to `line`, and a lost connection is made again after a pause.
    public func follow(_ hello: @escaping @Sendable () async -> [String: Any]?, line: @escaping @Sendable ([String: Any]) -> Void) {
        let path = path
        Thread.detachNewThread {
            var pause: UInt32 = 1
            while true {
                let semaphore = DispatchSemaphore(value: 0)
                nonisolated(unsafe) var first: [String: Any]?
                Task {
                    first = await hello()
                    semaphore.signal()
                }
                semaphore.wait()
                if let first, let data = try? JSONSerialization.data(withJSONObject: first), let fd = try? Self.connect(path) {
                    if Self.send(fd, data + Data([10])) {
                        pause = 1
                        var reader = LineReader(fd: fd)
                        while let next = reader.next() {
                            if let object = try? JSONSerialization.jsonObject(with: next) as? [String: Any] { line(object) }
                        }
                    }
                    close(fd)
                }
                sleep(pause)
                pause = min(pause * 2, 30)
            }
        }
    }

    static func connect(_ path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        guard fd >= 0 else { throw Failure.unreachable }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { close(fd); throw Failure.unreachable }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (i, byte) in bytes.enumerated() { raw[i] = byte }
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Glibc.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else { close(fd); throw Failure.unreachable }
        return fd
    }

    static func send(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = Glibc.send(fd, raw.baseAddress! + sent, raw.count - sent, Int32(MSG_NOSIGNAL))
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }
}

/// Lines from a socket, at most 16 MB each: a long conversation's history is one line.
struct LineReader {
    let fd: Int32
    var buffer = Data()

    init(fd: Int32) {
        self.fd = fd
    }

    mutating func next() -> Data? {
        var chunk = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            if let end = buffer.firstIndex(of: 10) {
                let line = buffer[buffer.startIndex..<end]
                buffer = Data(buffer[(end + 1)...])
                return Data(line)
            }
            guard buffer.count < 16 << 20 else { return nil }
            let n = recv(fd, &chunk, chunk.count, 0)
            guard n > 0 else {
                // The last line may come without its newline before the daemon closes.
                guard !buffer.isEmpty else { return nil }
                defer { buffer = Data() }
                return buffer
            }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
}
