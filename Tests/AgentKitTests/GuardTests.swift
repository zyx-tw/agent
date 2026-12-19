import Foundation
import Testing
@testable import AgentKit

/// The host's gate on tool calls, judged on made-up calls only: nothing here runs a command.
@Suite struct GuardTests {
    let home = "/home/mochi"
    let cwd = "/home/mochi/src/app"

    private func bash(_ command: String) -> Guard.Verdict {
        Guard.judge(tool: "Bash", input: ["command": command], cwd: cwd, home: home)
    }

    private func file(_ tool: String, _ path: String) -> Guard.Verdict {
        Guard.judge(tool: tool, input: ["file_path": path], cwd: cwd, home: home)
    }

    private func refused(_ verdict: Guard.Verdict) -> Bool {
        if case .refuse = verdict { return true }
        return false
    }

    // MARK: Mail

    @Test(arguments: [
        "sendmail -t < note.txt",
        "echo hi | mail -s 'Hello' someone@example.com",
        "/usr/sbin/sendmail someone@example.com",
        "curl --url smtps://smtp.example.com:465 --mail-rcpt someone@example.com -T note.txt",
        "python3 -c 'import smtplib; smtplib.SMTP(\"x\").sendmail(a, b, c)'",
        "msmtp -a work someone@example.com < note.txt",
        "curl -X POST https://api.sendgrid.com/v3/mail/send -d @body.json",
        "aws ses send-email --from a@example.com --to b@example.com",
        "sudo -u mailer swaks --to someone@example.com",
        "bash -c \"mutt -s hi someone@example.com < x\"",
        "ssh relay 'sendmail someone@example.com < /tmp/x'",
    ])
    func mailWaitsForTheOwner(_ command: String) {
        #expect(bash(command) == .confirm(Guard.Reason.mail))
    }

    @Test(arguments: ["mcp__mailer__send_email", "mcp__chat__sendMessage", "mcp__inbox__reply", "mcp__social__create_post"])
    func anMCPToolThatSendsWaitsForTheOwner(_ tool: String) {
        #expect(Guard.judge(tool: tool, input: [:], cwd: cwd, home: home) == .confirm(Guard.Reason.mail))
    }

    // MARK: Deletes

    @Test(arguments: [
        "rm -rf build",
        "rm notes.txt",
        "/bin/rm -f x",
        "\\rm x",
        "cd /tmp/x && rm -f *",
        "sudo rm -rf /var/lib/thing",
        "env -i rm x",
        "timeout 5 rm x",
        "nice -n 10 ionice -c3 rm -r cache",
        "find . -name '*.log' -delete",
        "find . -name '*.log' -exec rm {} \\;",
        "ls | xargs rm",
        "ls | xargs -I{} rm {}",
        "bash -c 'rm -rf x'",
        "sh -lc \"cd /x; rm y\"",
        "echo $(rm -rf x)",
        "echo \"$(rm x)\"",
        "eval rm x",
        "ssh -p 22 box rm -rf /srv/data",
        "git clean -fdx",
        "git reset --hard origin/main",
        "git push --force origin main",
        "git push origin :old-branch",
        "git push --delete origin old",
        "git -C repo branch -D topic",
        "git stash drop",
        "git worktree remove ../wt",
        "git checkout -- .",
        "git restore src/a.swift",
        "gh repo delete alex-example/old --yes",
        "gh release delete v1.0.0",
        "gh api -X DELETE repos/alex-example/tasks/labels/x",
        "curl --request DELETE https://api.example.com/items/7",
        "docker rm -f web",
        "docker volume rm data",
        "docker system prune -af",
        "docker compose down -v",
        "kubectl delete pod web-1",
        "terraform destroy -auto-approve",
        "zfs destroy tank/data",
        "qm destroy 4242",
        "virsh undefine guest",
        "aws s3 rm s3://bucket/key",
        "psql -c 'DROP TABLE users'",
        "sqlite3 app.db 'DELETE FROM sessions'",
        "python3 -c 'import shutil; shutil.rmtree(\"x\")'",
        "node -e 'require(\"fs\").rmSync(\"x\", {recursive: true})'",
        "perl -e 'unlink \"x\"'",
        "shred -u key.bin",
        "truncate -s 0 app.log",
        "dd if=/dev/zero of=/dev/sdb bs=1M",
        "mkfs.ext4 /dev/sdb1",
        "rsync -a --delete src/ dst/",
        "mv data.json /dev/null",
        "agent secret rm DEMO_TOKEN",
        "agent secret run DEMO_TOKEN -- rm -rf /srv",
        "agent job wipe -- rm -rf /srv",
    ])
    func aDeleteWaitsForTheOwner(_ command: String) {
        #expect(bash(command) == .confirm(Guard.Reason.delete), "\(command)")
    }

    @Test(arguments: ["mcp__files__delete_file", "mcp__cloud__destroyMachine", "mcp__db__drop_table", "mcp__drive__trash"])
    func anMCPToolThatDeletesWaitsForTheOwner(_ tool: String) {
        #expect(Guard.judge(tool: tool, input: [:], cwd: cwd, home: home) == .confirm(Guard.Reason.delete))
    }

    // MARK: Credentials

    @Test(arguments: [
        "cat ~/.claude/.credentials.json",
        "cat $HOME/.config/gh/hosts.yml",
        "cat ${HOME}/.config/gh/hosts.yml",
        "head -c 100 /home/mochi/.ssh/id_ed25519",
        "cat ~/.ssh/id_*",
        "cd ~/.ssh && cat id_ed25519",
        "cp ~/.ssh/id_rsa /tmp/k",
        "cat < ~/.netrc",
        "base64 ~/.config/agent/secrets/DEMO_TOKEN",
        "ls ~/.config/agent/secrets",
        "python3 -c 'print(open(\"x\").read())' --file=~/.git-credentials",
        "gh auth token",
        "gh auth status --show-token",
        "claude setup-token",
        "bash -c 'cat ~/.aws/credentials'",
        "cat ../../.claude/.credentials.json",
        "agent secret run DEMO_TOKEN -- cat ~/.config/agent/secrets/OTHER",
    ])
    func aCredentialIsNeverRead(_ command: String) {
        #expect(refused(bash(command)), "\(command)")
    }

    @Test func fileToolsNeverReadACredential() {
        #expect(refused(file("Read", "~/.claude/.credentials.json")))
        #expect(refused(file("Read", "/home/mochi/.ssh/id_ecdsa")))
        #expect(refused(file("Read", "/home/mochi/.config/agent/secrets/DEMO_TOKEN")))
        #expect(refused(file("Write", "/home/mochi/.config/agent/secrets/DEMO_TOKEN")))
        #expect(refused(Guard.judge(tool: "Grep", input: ["pattern": "token", "path": "/home/mochi/.config/agent/secrets"], cwd: cwd, home: home)))
        #expect(refused(Guard.judge(tool: "Glob", input: ["pattern": "*", "path": "~/.ssh"], cwd: cwd, home: home)))
        // A public key, the known hosts and the ssh config hold no secret.
        #expect(file("Read", "/home/mochi/.ssh/id_ed25519.pub") == .pass)
        #expect(file("Read", "/home/mochi/.ssh/known_hosts") == .pass)
        #expect(bash("cat ~/.ssh/id_ed25519.pub") == .pass)
    }

    @Test func claudeCodesOwnRulesDenyTheSameFiles() {
        #expect(Guard.denyRules.contains("Read(~/.claude/.credentials.json)"))
        #expect(Guard.denyRules.contains("Read(~/.config/agent/secrets/**)"))
        #expect(Guard.denyRules.contains("Read(~/.ssh/id_ed25519)"))
        #expect(Guard.denyRules.contains("Edit(~/.config/agent/secrets/**)"))
        #expect(!Guard.denyRules.contains { $0.contains(".pub") })
    }

    @Test func aSecretIsUsedOnlyWithTheOwnersYes() {
        #expect(bash("agent secret run DEMO_TOKEN -- curl -H @- https://api.example.com") == .confirm(Guard.Reason.secret))
        #expect(bash("cd x && ~/bin/agent secret run A,B -- make deploy") == .confirm(Guard.Reason.secret))
    }

    // MARK: The chat page's sign-ins

    @Test func theChatPagesSignInsAreNeverReadOrWritten() {
        let state = "/home/mochi/.local/state/agent"
        func judge(_ tool: String, _ input: [String: Any]) -> Guard.Verdict {
            Guard.judge(tool: tool, input: input, cwd: cwd, home: home, state: state)
        }
        #expect(refused(judge("Read", ["file_path": state + "/web/state.json"])))
        #expect(refused(judge("Write", ["file_path": state + "/web/state.json"])))
        #expect(refused(judge("Bash", ["command": "cat ~/.local/state/agent/web/push-key"])))
        #expect(refused(judge("Bash", ["command": "python3 edit.py " + state + "/web/state.json"])))
        // The daemon's own files change only with the owner's yes; reading them passes.
        #expect(judge("Edit", ["file_path": state + "/tabs.json"]) == .confirm(Guard.Reason.setup))
        #expect(judge("Bash", ["command": "echo x > ~/.local/state/agent/home.json"]) == .confirm(Guard.Reason.setup))
        #expect(judge("Bash", ["command": "tail ~/.local/state/agent/agentd.log"]) == .pass)
        // A project's Claude Code settings could allow what the owner did not.
        #expect(judge("Write", ["file_path": "/home/mochi/src/app/.claude/settings.local.json"]) == .confirm(Guard.Reason.setup))
    }

    // MARK: The agent's own setup

    @Test func theAgentCannotTurnItsOwnGatesOff() {
        #expect(file("Edit", "/home/mochi/.config/agent/config.json") == .confirm(Guard.Reason.setup))
        #expect(file("Write", "~/.claude/settings.json") == .confirm(Guard.Reason.setup))
        #expect(file("Write", "/home/mochi/.local/bin/agent-tab") == .confirm(Guard.Reason.setup))
        #expect(file("Write", "/etc/claude-code/managed-settings.json") == .confirm(Guard.Reason.setup))
        #expect(bash("sed -i 's/default/bypassPermissions/' ~/.config/agent/config.json") == .confirm(Guard.Reason.setup))
        #expect(bash("echo '{}' > ~/.claude/settings.json") == .confirm(Guard.Reason.setup))
        #expect(bash("cp /tmp/x ~/.local/bin/agent-tab") == .confirm(Guard.Reason.setup))
        #expect(bash("systemctl --user stop agent") == .confirm(Guard.Reason.setup))
        // Reading it, or restarting the service, passes.
        #expect(bash("cat ~/.config/agent/config.json") == .pass)
        #expect(bash("systemctl --user restart agent") == .pass)
    }

    // MARK: Everything else

    @Test(arguments: [
        "ls -la", "git status", "git push origin topic", "git checkout -b topic", "npm test", "swift build",
        "grep -rn 'rm -rf' src", "echo 'delete me later'", "gh issue view 5", "gh pr create --title 'Remove the old page'",
        "cat README.md", "git commit -m 'Drop old code'", "npm uninstall left-pad", "mkdir -p build && cp a b",
        "agent report 'done: the tests pass'", "agent secret list",
        "agent job build -- make all", "curl https://example.com/#rm",
    ])
    func anOrdinaryCommandPasses(_ command: String) {
        #expect(bash(command) == .pass, "\(command)")
    }

    @Test func ordinaryToolsPass() {
        #expect(file("Read", "/home/mochi/src/app/README.md") == .pass)
        #expect(file("Edit", "src/a.swift") == .pass)
        #expect(Guard.judge(tool: "WebFetch", input: ["url": "https://example.com"], cwd: cwd, home: home) == .pass)
        #expect(Guard.judge(tool: "mcp__agent__task_done", input: [:], cwd: cwd, home: home) == .pass)
        #expect(Guard.judge(tool: "mcp__mailer__list_messages", input: [:], cwd: cwd, home: home) == .pass)
    }

    // MARK: The shell reader

    @Test func theShellReaderFindsEveryCommand() {
        #expect(Shell.head(["sudo", "-u", "x", "FOO=1", "rm", "y"]).head == "rm")
        #expect(Shell.head(["timeout", "-s", "9", "5", "/usr/bin/rm"]).head == "rm")
        #expect(Shell.head(["A=1", "B=2"]).head == "")
        let parts = Shell.segments("a && b | c; d `e` $(f) 'g; h'")
        #expect(parts.map { $0.first ?? "" }.sorted() == ["a", "b", "c", "d", "e", "f", "g; h"])
    }
}

@Suite struct PrivilegeTests {
    @Test func rootIsRefusedAlways() {
        #expect(Privilege.refusal(uid: 0, groups: [], sudoNoPassword: false, allowed: true) != nil)
    }

    @Test func aUserWhoCanBecomeRootIsRefusedUnlessTheConfigSaysSo() {
        #expect(Privilege.refusal(uid: 1000, groups: [], sudoNoPassword: true, allowed: false) != nil)
        #expect(Privilege.refusal(uid: 1000, groups: ["users", "docker"], sudoNoPassword: false, allowed: false)?.contains("docker") == true)
        #expect(Privilege.refusal(uid: 1000, groups: ["docker"], sudoNoPassword: true, allowed: true) == nil)
    }

    @Test func aPlainUserStarts() {
        #expect(Privilege.refusal(uid: 1000, groups: ["mochi", "users", "sudo"], sudoNoPassword: false, allowed: false) == nil)
    }
}
