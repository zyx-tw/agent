import Foundation

/// The host's own gate on every tool call, in every permission mode: Claude Code runs it as a `PreToolUse` hook
/// (`agent-tab guard`) before its own permission rules.
///
/// - A call that would read a credential is refused outright: the owner cannot allow it from chat either.
/// - A call that would send mail, delete data, or change the agent's own setup waits for the owner's yes.
/// - Every other call passes on to Claude Code's permission rules and mode.
///
/// It reads a shell command as words, not as a shell runs it: a command that hides what it does (a script file, an
/// encoded string) passes here, and is left to the permission mode. In every mode but `bypassPermissions` such a
/// command asks the owner anyway. It errs toward asking: a word that only looks like a delete asks once too often.
public enum Guard {
    public enum Verdict: Equatable, Sendable {
        case pass
        /// Waits for the owner; the reason is shown with the request.
        case confirm(String)
        /// Refused, with the reason Claude reads.
        case refuse(String)
    }

    // MARK: What is guarded

    /// Files that hold a credential, relative to the home folder: no tool reads them. A path that ends in `/` is a
    /// folder, and everything in it.
    public static let secrets = [
        ".config/agent/secrets/", ".claude/.credentials.json", ".config/gh/hosts.yml", ".git-credentials", ".netrc",
        ".aws/credentials", ".docker/config.json", ".codex/auth.json", ".kube/config", ".npmrc", ".pypirc",
        ".config/gcloud/",
    ]

    /// The secret store's folder, relative to the home folder (`agent secret`).
    public static let store = ".config/agent/secrets"

    /// The files of `~/.ssh` that hold no secret. Any other file there is a key.
    static let sshPublic: Set<String> = ["known_hosts", "known_hosts.old", "config", "authorized_keys"]

    /// The agent's own setup, relative to the home folder: a change waits for the owner, so the agent cannot turn
    /// its own gates off.
    public static let setup = [
        ".config/agent/", ".config/systemd/user/agent", ".local/bin/agent", ".local/bin/claude", ".local/share/claude/",
        ".claude/settings.json", ".claude/settings.local.json", "/etc/claude-code/",
    ]

    /// Claude Code's own deny rules for the same files, so its built-in tools and the shell commands it can read
    /// (`cat`, `head`, a redirect) refuse them before this hook runs.
    public static let denyRules: [String] = {
        var rules = secrets.map { $0.hasSuffix("/") ? "Read(~/\($0)**)" : "Read(~/\($0))" }
        rules += ["id_rsa", "id_ecdsa", "id_ecdsa_sk", "id_ed25519", "id_ed25519_sk", "id_dsa"].map { "Read(~/.ssh/\($0))" }
        rules.append("Edit(~/\(store)/**)")
        return rules
    }()

    // MARK: The verdict

    /// The verdict on one call, as Claude Code's hook gives it: the tool's name and input, the folder it runs in.
    /// `state` is the daemon's state folder (`paths.state`): what the daemon and the chat page write there is theirs.
    public static func judge(tool: String, input: [String: Any], cwd: String?, home: String, state: String? = nil) -> Verdict {
        let places = Places(home: home, state: state)
        switch tool {
        case "Bash":
            return command(input["command"] as? String ?? "", cwd: cwd, places: places)
        case "Read", "Grep", "Glob", "LS":
            for path in paths(input) where places.secret(resolve(path, cwd: cwd, home: home)) {
                return .refuse(refusal)
            }
            return .pass
        case "Write", "Edit", "MultiEdit", "NotebookEdit":
            for path in paths(input) {
                let real = resolve(path, cwd: cwd, home: home)
                if places.secret(real) { return .refuse(refusal) }
                if places.own(real) { return .confirm(Reason.setup) }
            }
            return .pass
        default:
            if tool.hasPrefix("mcp__") { return mcp(tool) }
            return .pass
        }
    }

    public enum Reason {
        public static let secret = "It uses a stored secret: the owner says yes first."
        public static let mail = "It sends mail or a message: the owner says yes first."
        public static let delete = "It deletes data: the owner says yes first."
        public static let setup = "It changes the agent's own setup: the owner says yes first."
    }

    static let refusal = "Refused: this reads a credential. Credentials never enter a conversation. To use a secret, "
        + "the owner stores it with `agent secret set <NAME>`, and a command gets it with `agent secret run <NAME> -- <command>`."

    // MARK: File tools

    static func paths(_ input: [String: Any]) -> [String] {
        ["file_path", "notebook_path", "path"].compactMap { input[$0] as? String }.filter { !$0.isEmpty }
    }

    /// A path made absolute: `~` and `$HOME` for the home folder, a relative one from `cwd`, `.` and `..` folded.
    /// Links are not followed: a link to a secret is caught by Claude Code's own rules, which resolve it.
    static func resolve(_ path: String, cwd: String?, home: String) -> String {
        var path = path
        for prefix in ["${HOME}", "$HOME", "~"] where path == prefix || path.hasPrefix(prefix + "/") {
            path = home + path.dropFirst(prefix.count)
            break
        }
        if !path.hasPrefix("/") { path = (cwd ?? home) + "/" + path }
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            if part == "." || part.isEmpty { continue }
            if part == ".." { _ = parts.popLast(); continue }
            parts.append(part)
        }
        return "/" + parts.joined(separator: "/")
    }

    /// The folders the gate knows, for one host.
    struct Places {
        let home: String
        let state: String?

        /// A credential, or what signs the owner in: the chat page's sign-ins and push key in `<state>/web`.
        func secret(_ path: String) -> Bool {
            if let state, Guard.under(beforeGlob(path), state + "/web") { return true }
            return Guard.secret(path, home: home)
        }

        /// The agent's setup: its config, programs and service, the daemon's state, and Claude Code's settings
        /// files, a project's included.
        func own(_ path: String) -> Bool {
            if let state, Guard.under(beforeGlob(path), state) { return true }
            if path.hasSuffix("/.claude/settings.json") || path.hasSuffix("/.claude/settings.local.json") { return true }
            return Guard.own(path, home: home)
        }
    }

    /// Whether `path` is `folder` or inside it.
    static func under(_ path: String, _ folder: String) -> Bool {
        let folder = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        return path == folder || path.hasPrefix(folder + "/")
    }

    /// Whether an absolute path is a credential, or a folder that holds only credentials. A glob counts from the
    /// folder before its first wildcard.
    static func secret(_ path: String, home: String) -> Bool {
        let path = beforeGlob(path)
        for name in secrets {
            let full = home + "/" + name
            if name.hasSuffix("/") {
                if path + "/" == full || path.hasPrefix(full) { return true }
            } else if path == full {
                return true
            }
        }
        let ssh = home + "/.ssh"
        if path == ssh { return true }
        if path.hasPrefix(ssh + "/") {
            let file = String(path.dropFirst(ssh.count + 1))
            if file.isEmpty || file.contains("/") { return true }
            return !(file.hasSuffix(".pub") || sshPublic.contains(file))
        }
        return false
    }

    /// Whether an absolute path is part of the agent's own setup.
    static func own(_ path: String, home: String) -> Bool {
        let path = beforeGlob(path)
        return setup.contains { name in
            let full = name.hasPrefix("/") ? name : home + "/" + name
            return path.hasPrefix(full) || path + "/" == full
        }
    }

    static func beforeGlob(_ path: String) -> String {
        guard let star = path.firstIndex(where: { "*?[{".contains($0) }) else { return path }
        var head = String(path[..<star])
        if head.hasSuffix("/") { head.removeLast() } else if let slash = head.lastIndex(of: "/") { head = String(head[..<slash]) }
        return head.isEmpty ? "/" : head
    }

    // MARK: MCP tools

    /// An MCP tool by its name: one that sends or deletes waits for the owner. The host's own `agent` server says
    /// for itself what it may do (`agent-tasks`).
    static func mcp(_ tool: String) -> Verdict {
        let parts = tool.components(separatedBy: "__")
        guard parts.count >= 3, parts[1] != "agent" else { return .pass }
        let words = Set(split(parts.dropFirst(2).joined(separator: "_")))
        if !words.isDisjoint(with: ["delete", "remove", "destroy", "purge", "drop", "erase", "wipe", "trash", "unlink"]) {
            return .confirm(Reason.delete)
        }
        if !words.isDisjoint(with: ["send", "reply", "forward", "post", "publish", "invite", "sendmail", "email"]) {
            return .confirm(Reason.mail)
        }
        return .pass
    }

    /// A name's words, lowercase: `send_email`, `sendEmail` and `send-email` are each `send` and `email`.
    static func split(_ name: String) -> [String] {
        var words: [String] = [], word = ""
        var last: Character?
        for c in name {
            if c == "_" || c == "-" || c == "." || c == " " {
                if !word.isEmpty { words.append(word) }
                word = ""
            } else {
                if c.isUppercase, let last, last.isLowercase, !word.isEmpty { words.append(word); word = "" }
                word.append(c)
            }
            last = c
        }
        if !word.isEmpty { words.append(word) }
        return words.map { $0.lowercased() }
    }

    // MARK: Shell commands

    static func command(_ text: String, cwd: String?, places: Places) -> Verdict {
        let segments = Shell.segments(text)
        // A credential first: it is refused whatever else the command does.
        if credential(text, segments: segments, cwd: cwd, places: places) { return .refuse(refusal) }
        if mail(text, segments: segments) { return .confirm(Reason.mail) }
        if delete(text, segments: segments) { return .confirm(Reason.delete) }
        if changesSetup(text, segments: segments, cwd: cwd, places: places) { return .confirm(Reason.setup) }
        // A secret goes only into a command the owner has seen, in every mode: masking hides the value, not what
        // the command does with it.
        if segments.contains(where: { Shell.head($0).head == "agent" && Shell.head($0).rest.starts(with: ["secret", "run"]) }) {
            return .confirm(Reason.secret)
        }
        return .pass
    }

    /// Commands that print a credential without naming its file.
    static func credential(_ text: String, segments: [[String]], cwd: String?, places: Places) -> Bool {
        for words in segments {
            for word in words {
                guard let path = Shell.path(word) else { continue }
                if places.secret(resolve(path, cwd: cwd, home: places.home)) { return true }
            }
            let (head, rest) = Shell.head(words)
            if head == "gh", rest.starts(with: ["auth", "token"]) { return true }
            if head == "gh", rest.first == "auth", rest.contains("--show-token") || rest.contains("-t") { return true }
            if head == "claude", rest.first == "setup-token" { return true }
        }
        // A folder named in a `cd` before: `cd ~/.ssh && cat id_ed25519` is caught by the `cd`.
        return false
    }

    static let mailers: Set<String> = ["sendmail", "mail", "mailx", "mutt", "neomutt", "msmtp", "ssmtp", "swaks",
                                       "s-nail", "mpack", "exim", "exim4", "postdrop"]
    static let mailText = [
        "smtp://", "smtps://", "--mail-rcpt", "--mail-from", "smtplib", "nodemailer", "net/smtp", "net::smtp", "phpmailer",
        "api.sendgrid.com", "api.mailgun.net", "api.resend.com", "api.postmarkapp.com", "api.brevo.com",
        "mandrillapp.com", "gmail.googleapis.com", "/sendmail", "send-email", "send-raw-email", "send-bulk-email",
    ]

    static func mail(_ text: String, segments: [[String]]) -> Bool {
        let lower = text.lowercased()
        if mailText.contains(where: { lower.contains($0) }) { return true }
        return segments.contains { mailers.contains(Shell.head($0).head) }
    }

    /// Commands that delete by their name alone.
    static let deleters: Set<String> = ["rm", "rmdir", "unlink", "shred", "srm", "wipe", "wipefs", "truncate", "dropdb",
                                        "dropuser", "lvremove", "vgremove", "pvremove", "blkdiscard", "trash", "trash-put",
                                        "gio-trash"]
    /// Words that delete as a subcommand of most tools (`kubectl delete`, `zfs destroy`, `docker rmi`).
    static let deleteWords: Set<String> = ["delete", "destroy", "purge", "prune", "rmi", "rb", "undefine", "vol-delete",
                                           "uninstall", "remove"]
    /// Tools whose words are text, not subcommands.
    static let wordy: Set<String> = ["echo", "printf", "grep", "egrep", "fgrep", "rg", "ag", "man", "cat", "less", "head",
                                     "tail", "sed", "awk", "jq", "agent", "apt", "apt-get", "brew", "npm", "pnpm", "yarn",
                                     "bun", "pip", "pip3", "pipx", "cargo", "go", "swift", "dnf", "yum", "snap"]
    static var deleteText: [Regex<Substring>] { [
        /(?i)\b(?:drop\s+(?:table|database|schema|view|index|user|role)|truncate\s+table|delete\s+from)\b/,
        /(?i)(?:-X|--request|--method)[\s=]*['"]?delete\b/,
        /(?i)\b(?:os\.(?:remove|unlink|rmdir|removedirs)|shutil\.rmtree|unlink|rmtree|rmSync|unlinkSync|rmdirSync|fs\.rm\(|fs\.promises\.rm|File\.delete|FileUtils\.rm|removeItem)/,
    ] }

    static func delete(_ text: String, segments: [[String]]) -> Bool {
        if deleteText.contains(where: { text.contains($0) }) { return true }
        for words in segments {
            let (head, rest) = Shell.head(words)
            if head.hasPrefix("mkfs") || deleters.contains(head) { return true }
            // A delete command handed on by a tool this does not know (`parallel rm`, `ionice -c3 rm`).
            if !wordy.contains(head), rest.contains(where: { ["rm", "rmdir", "shred", "wipefs"].contains(($0 as NSString).lastPathComponent) }) {
                return true
            }
            switch head {
            case "agent": if rest.starts(with: ["secret", "rm"]) { return true }
            case "git": if git(rest) { return true }
            case "find": if rest.contains("-delete") { return true }
            case "dd": if rest.contains(where: { $0.hasPrefix("of=") }) { return true }
            case "rsync": if rest.contains(where: { $0.hasPrefix("--delete") || $0.hasPrefix("--remove-source") }) { return true }
            case "mv": if rest.last == "/dev/null" { return true }
            case "terraform", "tofu": if rest.first == "destroy" || rest.contains("-destroy") { return true }
            case "docker", "podman", "nerdctl":
                if rest.contains(where: { ["rm", "rmi", "prune", "remove"].contains($0) }) { return true }
                if rest.contains("down"), rest.contains("-v") || rest.contains("--volumes") { return true }
            default:
                if !wordy.contains(head), rest.contains(where: { deleteWords.contains($0.lowercased()) }) { return true }
                // `gh repo delete`, `aws s3 rm`: a cloud tool's `rm`.
                if ["aws", "gsutil", "gcloud", "az", "rclone", "mc", "s3cmd", "gh"].contains(head), rest.contains("rm") { return true }
            }
        }
        return false
    }

    /// A git command that loses work or history: its own or a remote's.
    static func git(_ args: [String]) -> Bool {
        var args = args[...]
        // Global options before the subcommand: `-C <dir>`, `-c <key=value>`, `--git-dir=…`.
        while let first = args.first, first.hasPrefix("-") {
            args = args.dropFirst()
            if first == "-C" || first == "-c" { args = args.dropFirst() }
        }
        guard let sub = args.first else { return false }
        let rest = Array(args.dropFirst())
        switch sub {
        case "clean": return !rest.contains("-n") && !rest.contains("--dry-run")
        case "reset": return rest.contains("--hard") || rest.contains("--merge") || rest.contains("--keep")
        case "push":
            return rest.contains { ["-f", "--force", "-d", "--delete", "--mirror", "--prune"].contains($0)
                || $0.hasPrefix("--force-with-lease") || $0.hasPrefix("--force-if-includes")
                || (($0.hasPrefix(":") || $0.hasPrefix("+")) && $0.count > 1) }
        case "branch": return rest.contains { ["-d", "-D", "--delete"].contains($0) }
        case "tag": return rest.contains { ["-d", "--delete"].contains($0) }
        case "stash": return rest.first == "drop" || rest.first == "clear"
        case "worktree": return rest.first == "remove" || rest.first == "prune"
        case "rm", "filter-branch", "filter-repo", "prune", "gc", "reflog":
            return sub != "reflog" || rest.first == "expire" || rest.first == "delete"
        case "restore": return !rest.contains("--staged") || rest.contains("--worktree")
        case "checkout": return rest.contains("--") || rest.contains(".") || rest.contains("-f") || rest.contains("--force")
        case "update-ref": return rest.contains("-d")
        default: return false
        }
    }

    /// A command that writes to the agent's own setup or stops its services.
    static func changesSetup(_ text: String, segments: [[String]], cwd: String?, places: Places) -> Bool {
        for words in segments {
            let (head, rest) = Shell.head(words)
            if head == "systemctl", rest.contains(where: { $0.hasPrefix("agent") }),
               rest.contains(where: { ["stop", "disable", "mask", "kill", "edit", "revert", "set-property"].contains($0) }) {
                return true
            }
        }
        let named = segments.joined().contains { word in
            Shell.path(word).map { places.own(resolve($0, cwd: cwd, home: places.home)) } ?? false
        }
        guard named else { return false }
        // Only reading it passes: every part of the command is a reader, with no redirect into a file.
        let readers: Set<String> = ["cat", "head", "tail", "less", "grep", "rg", "ls", "stat", "wc", "diff", "file", "jq",
                                    "sha256sum", "md5sum", "readlink", "realpath", "test", "[", "cd", "pwd", "systemctl",
                                    "journalctl", "which", "type", "agent", "agentd", "agent-tab", "agent-tasks", "claude"]
        let writes = Shell.redirectsToFile(text)
        let readOnly = segments.allSatisfy { readers.contains(Shell.head($0).head) }
            && !segments.contains { Shell.head($0).head == "jq" && $0.contains { $0 == "-i" || $0 == "--in-place" } }
        return writes || !readOnly
    }
}

// MARK: A shell command as words

/// Splits a shell command into its simple commands, each a list of words, quotes removed. Not a shell: enough to
/// find what each part of a command runs. The command of a `bash -c`, `eval`, `ssh host …` or `xargs` is split
/// too, and so is what `find -exec` runs.
public enum Shell {
    public static func segments(_ text: String, depth: Int = 0) -> [[String]] {
        var segments: [[String]] = []
        var words: [String] = []
        var word = ""
        var inWord = false
        var quote: Character?
        let chars = Array(text)
        var i = 0
        func endWord() {
            if inWord { words.append(word) }
            word = ""; inWord = false
        }
        func endSegment() {
            endWord()
            if !words.isEmpty { segments.append(words) }
            words = []
        }
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                if c == q { quote = nil }
                else if q == "\"", c == "\\", i + 1 < chars.count { i += 1; word.append(chars[i]) }
                else if q == "\"", c == "$", i + 1 < chars.count, chars[i + 1] == "(" {
                    // A command inside double quotes runs too: its text is split as a command of its own.
                    var level = 0, j = i + 1
                    var inner = ""
                    while j < chars.count {
                        if chars[j] == "(" { level += 1; if level == 1 { j += 1; continue } }
                        if chars[j] == ")" { level -= 1; if level == 0 { break } }
                        inner.append(chars[j]); j += 1
                    }
                    if depth < 4 { segments += self.segments(inner, depth: depth + 1) }
                    word.append(contentsOf: "$(" + inner + ")")
                    i = j
                } else { word.append(c) }
                i += 1
                continue
            }
            switch c {
            case "'", "\"":
                quote = c; inWord = true
            case "\\":
                if i + 1 < chars.count { i += 1; if chars[i] != "\n" { word.append(chars[i]); inWord = true } }
            case " ", "\t":
                endWord()
            case "\n", ";", "&", "|", "(", ")", "`", "{", "}":
                // `{` and `}` only group when they stand alone; inside a word (`${HOME}`, `a{b,c}`) they are text.
                if (c == "{" || c == "}"), inWord { word.append(c); break }
                // `$(…)` runs a command of its own: it ends the word it is in, and its text is a segment.
                if c == "(", inWord, word.hasSuffix("$") { word.removeLast(); if word.isEmpty { inWord = false } }
                endSegment()
            case "#" where !inWord:
                while i < chars.count, chars[i] != "\n" { i += 1 }
                continue
            default:
                word.append(c); inWord = true
            }
            i += 1
        }
        if quote != nil { inWord = true }
        endSegment()
        // What a segment hands to another command runs too, and what that one hands on.
        var more: [[String]] = []
        var next = segments, level = depth
        while !next.isEmpty, level < 4 {
            next = next.flatMap { inner($0, depth: level) }
            more += next
            level += 1
        }
        return segments + more
    }

    /// The commands a command runs: `bash -c '<cmd>'`, `eval <cmd>`, `ssh <host> <cmd>`, `su -c <cmd>`,
    /// `xargs <cmd>`, `find … -exec <cmd> ;`, `watch <cmd>`.
    static func inner(_ words: [String], depth: Int) -> [[String]] {
        let (head, rest) = head(words)
        var found: [[String]] = []
        let shells: Set<String> = ["bash", "sh", "zsh", "dash", "ksh", "fish", "su", "runuser"]
        if shells.contains(head), let at = rest.firstIndex(of: "-c"), at + 1 < rest.count {
            found += segments(rest[(at + 1)...].joined(separator: " "), depth: depth + 1)
        } else if shells.contains(head), let at = rest.firstIndex(where: { $0.hasPrefix("-") && $0.contains("c") && !$0.hasPrefix("--") }),
                  at + 1 < rest.count {
            found += segments(rest[(at + 1)...].joined(separator: " "), depth: depth + 1)
        }
        if head == "eval" || head == "watch" { found += segments(rest.joined(separator: " "), depth: depth + 1) }
        // The host's own wrappers: `agent secret run <names> -- <cmd>` and `agent job <name> -- <cmd>`.
        if head == "agent", rest.first == "job" || rest.starts(with: ["secret", "run"]), let dash = rest.firstIndex(of: "--"),
           dash + 1 < rest.count {
            found.append(Array(rest[(dash + 1)...]))
        }
        if head == "ssh" || head == "mosh" {
            // The first word that is not an option or an option's value is the host; the rest is its command.
            let valued: Set<String> = ["-b", "-c", "-D", "-E", "-e", "-F", "-I", "-i", "-J", "-L", "-l", "-m", "-O", "-o", "-p",
                                       "-Q", "-R", "-S", "-W", "-w", "-B"]
            var i = 0
            while i < rest.count, rest[i].hasPrefix("-") { i += valued.contains(rest[i]) ? 2 : 1 }
            if i + 1 < rest.count { found += segments(rest[(i + 1)...].joined(separator: " "), depth: depth + 1) }
        }
        if head == "xargs" {
            var i = 0
            let valued: Set<String> = ["-I", "-n", "-P", "-L", "-s", "-d", "-E", "-a"]
            while i < rest.count, rest[i].hasPrefix("-") { i += valued.contains(rest[i]) ? 2 : 1 }
            if i < rest.count { found.append(Array(rest[i...])) }
        }
        if head == "find" || head == "fd" {
            var i = 0
            while i < rest.count {
                if ["-exec", "-execdir", "-ok", "-okdir", "-x", "--exec", "-X", "--exec-batch"].contains(rest[i]) {
                    let cmd = rest[(i + 1)...].prefix { $0 != ";" && $0 != "+" && $0 != "\\;" }
                    if !cmd.isEmpty { found.append(Array(cmd)) }
                    i += cmd.count + 1
                }
                i += 1
            }
        }
        return found
    }

    /// The program a simple command runs, by its file name, past wrappers (`sudo`, `env`, `nohup`, `timeout 5`…)
    /// and variable settings, and the words after it.
    public static func head(_ words: [String]) -> (head: String, rest: [String]) {
        var i = 0
        let wrappers: Set<String> = ["sudo", "doas", "env", "nohup", "nice", "ionice", "time", "command", "exec", "builtin",
                                     "stdbuf", "setsid", "unbuffer", "chronic", "caffeinate", "systemd-run", "flock", "timeout",
                                     "then", "do", "else", "if", "while", "until", "!", "run0"]
        while i < words.count {
            let word = words[i]
            if word.contains("="), !word.hasPrefix("-"), !word.hasPrefix("="), word.split(separator: "=").first.map({ $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } }) == true {
                i += 1; continue
            }
            let name = (word as NSString).lastPathComponent
            guard wrappers.contains(name) else { break }
            i += 1
            // A wrapper's own options and their values: `sudo -u x`, `timeout -s 9 5`, `nice -n 5`, `flock f`.
            let valued = wrapperValues[name] ?? []
            while i < words.count, words[i].hasPrefix("-"), words[i] != "-" {
                let option = words[i]
                i += 1
                if option == "--" { break }
                if valued.contains(option), i < words.count { i += 1 }
            }
            if name == "timeout", i < words.count, words[i].first?.isNumber == true { i += 1 }
            if name == "flock", i < words.count { i += 1 }
        }
        guard i < words.count else { return ("", []) }
        return (((words[i] as NSString).lastPathComponent).lowercased(), Array(words[(i + 1)...]))
    }

    /// The options of each wrapper that take a value as the next word.
    static let wrapperValues: [String: Set<String>] = [
        "sudo": ["-u", "-g", "-h", "-p", "-C", "-U", "-r", "-t", "-D", "-R", "--user", "--group", "--host", "--prompt"],
        "doas": ["-u", "-C"], "run0": ["-u", "--user", "-g", "--group", "-D", "--chdir"],
        "env": ["-u", "--unset", "-C", "--chdir", "-S", "--split-string"],
        "nice": ["-n", "--adjustment"], "ionice": ["-c", "-n", "-p", "-P", "-u"],
        "timeout": ["-s", "--signal", "-k", "--kill-after"], "stdbuf": ["-i", "-o", "-e"],
        "flock": ["-w", "--timeout", "-E", "--conflict-exit-code", "-c", "--command"],
        "systemd-run": ["-u", "--unit", "-p", "--property", "-E", "--setenv", "-M", "--machine", "--description", "--slice",
                        "--uid", "--gid", "-H", "--host", "--working-directory", "--nice", "--on-active", "--on-calendar"],
        "setsid": [], "nohup": [], "time": ["-f", "--format", "-o", "--output"], "chronic": [], "unbuffer": [],
    ]

    /// A word that may name a file, without what a shell puts before it: a redirect (`<`, `2>`) or an option's
    /// `name=`. Nil for a word that names no path.
    static func path(_ word: String) -> String? {
        var word = Substring(word)
        if let match = word.prefixMatch(of: /[0-9&]*[<>]+/) { word = word[match.range.upperBound...] }
        if !word.hasPrefix("/"), !word.hasPrefix("~"), !word.hasPrefix("$"), let eq = word.firstIndex(of: "="),
           word[..<eq].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) {
            word = word[word.index(after: eq)...]
        }
        guard word.contains("/") || word.hasPrefix("~") || word.hasPrefix("$HOME") || word.hasPrefix("${HOME}")
            || word.hasPrefix(".") else { return nil }
        if word.contains("://") { return nil }
        return String(word)
    }

    /// Whether the command writes output into a file: a `>` or `>>` not to `/dev/null` or a descriptor, or `tee`.
    static func redirectsToFile(_ text: String) -> Bool {
        if text.contains(/(^|[\s|;&])tee\s/) { return true }
        for match in text.matches(of: /[0-9&]?>>?\s*([^\s;&|]+)/) {
            let target = String(match.1)
            if target == "/dev/null" || target.hasPrefix("&") { continue }
            return true
        }
        return false
    }
}
