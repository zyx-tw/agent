import Foundation
import Testing
@testable import AgentKit
#if canImport(Glibc)
import Glibc
#endif

/// Two ends of a Unix socket, as handles that close their descriptors.
private func pair() -> (FileHandle, FileHandle) {
    var fds: [Int32] = [0, 0]
    #if canImport(Glibc)
    let kind = Int32(SOCK_STREAM.rawValue)
    #else
    let kind = SOCK_STREAM
    #endif
    #expect(socketpair(AF_UNIX, kind, 0, &fds) == 0)
    return (FileHandle(fileDescriptor: fds[0], closeOnDealloc: true), FileHandle(fileDescriptor: fds[1], closeOnDealloc: true))
}

private func timeOut(_ handle: FileHandle, ms: Int) {
    var limit = timeval(tv_sec: 0, tv_usec: .init(ms * 1000))
    setsockopt(handle.fileDescriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
}

@Test func readsWhatWasSent() throws {
    let (mine, theirs) = pair()
    try theirs.write(contentsOf: Data("hello\n".utf8))
    #expect(mine.nextChunk() == Data("hello\n".utf8))
}

@Test func anEndedStreamIsEmpty() throws {
    let (mine, theirs) = pair()
    try theirs.close()
    #expect(mine.nextChunk() == Data())
}

// The agent.app aborted when a read from agentd timed out, since `availableData` raises on a
// failed read. The same read here is nil, and the app goes on.
@Test func aTimedOutReadIsNil() {
    let (mine, theirs) = pair()
    timeOut(mine, ms: 200)
    #expect(mine.nextChunk() == nil)
    _ = theirs
}
