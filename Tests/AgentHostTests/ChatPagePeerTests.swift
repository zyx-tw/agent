import Foundation
import Testing
@testable import AgentHost

/// A /proc of made-up processes: each with a status, and optionally an exe link and a cgroup.
private struct FakeProc {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("proc-\(UUID().uuidString)")

    func add(_ pid: Int32, name: String, ppid: Int32, uid: UInt32, exe: String? = nil, cgroup: String? = nil,
             environ: String = "HOME=/home/alex\0PATH=/usr/bin\0") throws {
        let dir = root.appendingPathComponent("\(pid)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "Name:\t\(name)\nPPid:\t\(ppid)\nUid:\t\(uid)\t\(uid)\t\(uid)\t\(uid)\n".write(
            to: dir.appendingPathComponent("status"), atomically: true, encoding: .utf8)
        if let exe { try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent("exe").path, withDestinationPath: exe) }
        try Data(environ.utf8).write(to: dir.appendingPathComponent("environ"))
        if let cgroup { try cgroup.write(to: dir.appendingPathComponent("cgroup"), atomically: true, encoding: .utf8) }
    }
}

@Suite struct ChatPagePeerTests {
    let binary = "/home/alex/.local/bin/agent-web"
    let unit = "0::/user.slice/user-1000.slice/user@1000.service/app.slice/agent-web.service\n"

    @Test func onlyTheServiceCounts() throws {
        let proc = FakeProc()
        try proc.add(10, name: "agent-web", ppid: 2, uid: 1000, exe: binary, cgroup: unit)
        // The same binary started by a tab: its cgroup is the tab's.
        try proc.add(11, name: "agent-web", ppid: 9, uid: 1000, exe: binary,
                     cgroup: "0::/user.slice/user-1000.slice/user@1000.service/app.slice/agent.service/tab-1\n")
        // Another binary in the unit's cgroup, such as a shell the unit's command left.
        try proc.add(12, name: "agent-web", ppid: 10, uid: 1000, exe: "/usr/bin/python3", cgroup: unit)
        // Another user's.
        try proc.add(13, name: "agent-web", ppid: 2, uid: 1001, exe: binary, cgroup: unit)
        // The right binary and unit, with a library loaded into it.
        try proc.add(14, name: "agent-web", ppid: 2, uid: 1000, exe: binary, cgroup: unit, environ: "HOME=/h\0LD_PRELOAD=/tmp/x.so\0")
        // A copy of the binary elsewhere, with the same name.
        try proc.add(15, name: "agent-web", ppid: 2, uid: 1000, exe: "/tmp/agent-web", cgroup: unit)
        let p = proc.root.path
        #expect(!SocketPeer.chatPage(14, proc: p, binary: binary, uid: 1000))
        #expect(!SocketPeer.chatPage(15, proc: p, binary: binary, uid: 1000))
        #expect(SocketPeer.chatPage(10, proc: p, binary: binary, uid: 1000))
        #expect(!SocketPeer.chatPage(11, proc: p, binary: binary, uid: 1000))
        #expect(!SocketPeer.chatPage(12, proc: p, binary: binary, uid: 1000))
        #expect(!SocketPeer.chatPage(13, proc: p, binary: binary, uid: 1000))
        #expect(!SocketPeer.chatPage(99, proc: p, binary: binary, uid: 1000))
    }

    @Test func aCodeNeedsAnSSHSession() throws {
        let proc = FakeProc()
        try proc.add(100, name: "sshd", ppid: 1, uid: 0)
        try proc.add(101, name: "sshd-session", ppid: 100, uid: 1000)
        try proc.add(102, name: "bash", ppid: 101, uid: 1000)
        try proc.add(103, name: "agent-web", ppid: 102, uid: 1000)
        // A tab's tool: under agentd, which systemd runs.
        try proc.add(200, name: "systemd", ppid: 1, uid: 1000)
        try proc.add(201, name: "agentd", ppid: 200, uid: 1000)
        try proc.add(202, name: "bash", ppid: 201, uid: 1000)
        try proc.add(203, name: "agent-web", ppid: 202, uid: 1000)
        // A tab's process that names itself sshd-session: its parent is no root sshd.
        try proc.add(204, name: "sshd-session", ppid: 202, uid: 1000)
        try proc.add(205, name: "agent-web", ppid: 204, uid: 1000)
        let p = proc.root.path
        #expect(SocketPeer.underSSH(103, proc: p))
        #expect(!SocketPeer.underSSH(203, proc: p))
        #expect(!SocketPeer.underSSH(205, proc: p))
    }
}
