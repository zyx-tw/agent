import Foundation

/// Whether the user the agent runs as can become root. The agent runs as a user of its own with no way up: a tab
/// that runs as root, or as a user with sudo and no password, can change anything on the host, the gates included.
public enum Privilege {
    /// Groups whose members can become root without a password: they start containers or machines with the host's
    /// disks inside.
    public static let rootGroups: Set<String> = ["docker", "lxd", "incus-admin", "libvirt", "kvm-admin"]

    /// Why the agent may not start as this user, or nil when it may. Root is refused always; a user who can become
    /// root only when the config says `permissions.privileged`.
    public static func refusal(uid: uid_t, groups: [String], sudoNoPassword: Bool, allowed: Bool) -> String? {
        if uid == 0 {
            return "the agent runs as root; run it as a user of its own (see README, Install)"
        }
        guard !allowed else { return nil }
        if sudoNoPassword {
            return "this user can run sudo without a password, so the agent could become root; run it as a user of its own, "
                + "or set permissions.privileged to true in the config"
        }
        if let group = groups.sorted().first(where: { rootGroups.contains($0) }) {
            return "this user is in the \(group) group, which can become root; run the agent as a user of its own, "
                + "or set permissions.privileged to true in the config"
        }
        return nil
    }

    #if os(Linux)
    /// This process's groups, by name.
    public static func groups() -> [String] {
        let count = getgroups(0, nil)
        guard count > 0 else { return [] }
        var ids = [gid_t](repeating: 0, count: Int(count))
        let got = getgroups(count, &ids)
        guard got > 0 else { return [] }
        return ids.prefix(Int(got)).compactMap { id in getgrgid(id).flatMap { String(cString: $0.pointee.gr_name) } }
    }

    /// Whether `sudo -n true` works: sudo with no password. False when sudo is missing or asks for one.
    public static func sudoNoPassword(sudo: String = "/usr/bin/sudo") -> Bool {
        guard FileManager.default.isExecutableFile(atPath: sudo) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: sudo)
        process.arguments = ["-n", "true"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
    #endif
}
