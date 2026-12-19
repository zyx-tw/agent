import Foundation
#if canImport(Glibc)
import Glibc
#endif

extension FileHandle {
    /// The bytes ready to read, waiting for some when none are: empty at the end of the stream, nil when the read
    /// fails (a receive timeout, a reset connection). `availableData` raises an Objective-C exception on a failed
    /// read instead, which Swift cannot catch, so the whole app aborts: read a socket or a pipe with this.
    public func nextChunk(upTo limit: Int = 1 << 16) -> Data? {
        var buffer = [UInt8](repeating: 0, count: limit)
        while true {
            let count = buffer.withUnsafeMutableBytes { systemRead(fileDescriptor, $0.baseAddress, limit) }
            if count >= 0 { return Data(buffer[0..<count]) }
            if errno != EINTR { return nil }
        }
    }
}

/// read(2): inside `FileHandle` the bare name is the handle's own `read`.
private func systemRead(_ fd: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int {
    #if canImport(Glibc)
    Glibc.read(fd, buffer, count)
    #else
    Darwin.read(fd, buffer, count)
    #endif
}
