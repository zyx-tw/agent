import Foundation

extension RemoteAccount {
    /// Reads the answers Claude Code gives to `list_models` and `get_usage`.
    /// The models in Claude Code's answer to `list_models`.
    public static func models(_ answer: JSON?) -> [RemoteModel] {
        (answer?["models"]?.array ?? []).compactMap {
            guard let value = $0["value"]?.string else { return nil }
            return RemoteModel(value: value, name: $0["displayName"]?.string ?? value,
                               about: $0["description"]?.string ?? "", resolved: $0["resolvedModel"]?.string ?? "",
                               efforts: $0["supportedEffortLevels"]?.array?.compactMap(\.string))
        }
    }

    public init(models: JSON?, usage: JSON?) {
        let found = Self.models(models)
        let limits: [RemoteLimit] = (usage?["rate_limits"]?["limits"]?.array ?? []).compactMap {
            guard let group = $0["group"]?.string, case .number(let percent)? = $0["percent"] else { return nil }
            return RemoteLimit(kind: $0["kind"]?.string, group: group, model: $0["scope"]?["model"]?["display_name"]?.string, percent: percent,
                               resets: $0["resets_at"]?.string.flatMap(Self.date))
        }
        // An older Claude Code names its limits instead of listing them.
        let named: [RemoteLimit] = [("five_hour", "session", nil), ("seven_day", "weekly", nil), ("seven_day_opus", "weekly", "Opus")]
            .compactMap { (key: String, group: String, model: String?) in
            guard let limit = usage?["rate_limits"]?[key], case .number(let used)? = limit["utilization"] else { return nil }
            return RemoteLimit(kind: key, group: group, model: model, percent: used,
                               resets: limit["resets_at"]?.string.flatMap(Self.date))
        }
        self.init(models: found, limits: limits.isEmpty ? named : limits)
    }

    private static func date(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

extension RemoteLimit {
    /// Codex's limits in its app-server's answer to `account/rateLimits/read`, as rows beside Claude Code's: the
    /// 5-hour and the weekly window, whichever the plan has.
    public static func codex(_ answer: JSON?) -> [RemoteLimit] {
        ["primary", "secondary"].compactMap { key in
            guard let window = answer?["rateLimits"]?[key], let used = window["usedPercent"]?.number else { return nil }
            let long = (window["windowDurationMins"]?.number ?? 0) > 24 * 60
            return RemoteLimit(kind: "codex_" + key, group: long ? "weekly" : "session", model: "Codex", percent: used,
                               resets: window["resetsAt"]?.number.map { Date(timeIntervalSince1970: $0) })
        }
    }

    /// When Codex takes turns again: the last reset of the windows used up. Nil when none is, or none says.
    public static func codexLifts(_ answer: JSON?) -> Date? {
        codex(answer).filter { $0.percent >= 100 }.compactMap(\.resets).max()
    }
}
