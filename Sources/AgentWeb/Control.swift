import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// The chat page's own Unix socket, for the owner at the host: `agent-web code` asks it for a sign-in code, and
/// `agent-web sign-out` signs every browser out. It answers only a caller that `allowed` lets in: the owner in an
/// ssh session, never a program a tab started.
public enum Control {
    /// Serves `path` on a thread of its own until the process ends.
    public static func serve(path: String, store: Store, allowed: @escaping @Sendable (_ pid: Int32, _ uid: UInt32) -> Bool) throws {
        unlink(path)
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        guard fd >= 0 else { throw Daemon.Failure.unreachable }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Daemon.Failure.unreachable }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (i, byte) in bytes.enumerated() { raw[i] = byte }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 4) == 0 else { throw Daemon.Failure.unreachable }
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { continue }
                var timeout = timeval(tv_sec: 5, tv_usec: 0)
                setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                // struct ucred: pid, uid, gid.
                var credentials: (pid: Int32, uid: UInt32, gid: UInt32) = (0, 0, 0)
                var size = socklen_t(MemoryLayout.size(ofValue: credentials))
                let known = getsockopt(client, SOL_SOCKET, SO_PEERCRED, &credentials, &size) == 0
                var reader = LineReader(fd: client)
                let line = reader.next().flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                let wantsCode = line["code"] as? Bool == true, wantsOut = line["signOut"] as? Bool == true
                var reply: [String: Any] = ["error": "Run this in an ssh session of the host's owner."]
                if known, allowed(credentials.pid, credentials.uid) {
                    let semaphore = DispatchSemaphore(value: 0)
                    nonisolated(unsafe) var code: String?
                    nonisolated(unsafe) var signedOut = false
                    Task {
                        if wantsCode { code = await store.newCode() }
                        if wantsOut { signedOut = (try? await store.signOutAll()) != nil }
                        semaphore.signal()
                    }
                    semaphore.wait()
                    if let code { reply = ["code": code] } else if wantsOut { reply = signedOut ? ["ok": true] : ["error": "Could not save."] } else { reply = ["error": "Unknown request."] }
                }
                let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
                _ = Daemon.send(client, data + Data([10]))
                close(client)
            }
        }
    }

    /// The request from the command line, answered by the running chat page.
    public static func ask(path: String, _ request: [String: Any]) -> [String: Any]? {
        guard let fd = try? Daemon.connect(path) else { return nil }
        defer { close(fd) }
        guard let data = try? JSONSerialization.data(withJSONObject: request), Daemon.send(fd, data + Data([10])) else { return nil }
        var reader = LineReader(fd: fd)
        return reader.next().flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}
