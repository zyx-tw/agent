import Foundation

/// Whether Claude Code on this host is ready for a conversation the daemon starts: signed in with the official
/// `claude` login, as the account the config names, with its first-run setup done and the work folder trusted.
/// The daemon never signs in itself and never reads a credential: it reads what `claude auth status --json` says
/// and the flags Claude Code keeps in `~/.claude.json`.
public enum SignIn {
    /// Nil when ready; else what the owner must do, one sentence.
    /// - status: the output of `claude auth status --json`.
    /// - settings: the contents of `~/.claude.json`, nil when it is missing.
    /// - folder: the folder every conversation starts in (`paths.projects`).
    public static func missing(status: Data, settings: Data?, folder: String, email: String?) -> String? {
        let said = (try? JSONSerialization.jsonObject(with: status)) as? [String: Any] ?? [:]
        guard said["loggedIn"] as? Bool == true else {
            return "Claude Code is not signed in: run `claude` once as this user and sign in."
        }
        if let email {
            let signed = (said["email"] as? String) ?? ""
            guard signed.lowercased() == email.lowercased() else {
                return "Claude Code is signed in as \(signed.isEmpty ? "another account" : signed), not \(email): sign in with `claude auth login`."
            }
        }
        let kept = settings.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        guard kept["hasCompletedOnboarding"] as? Bool == true else {
            return "Claude Code's first-run setup is not done: run `claude` once as this user and finish it."
        }
        let project = (kept["projects"] as? [String: Any])?[folder] as? [String: Any]
        guard project?["hasTrustDialogAccepted"] as? Bool == true else {
            return "Claude Code does not trust \(folder) yet: run `cd \(folder) && claude` once and trust the folder."
        }
        return nil
    }
}
