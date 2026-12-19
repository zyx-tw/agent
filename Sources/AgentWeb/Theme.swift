import Foundation

/// The chat page's look, read from one JSON file (`docs/web.md`): its colors in light and dark, and its font. The
/// page's components take every color from these, so a theme changes them all without touching the page.
public struct Theme: Sendable, Equatable {
    /// `system` (the phone's own face) or `maple-mono` (from ui.zyx.tw, so the page loads it from there).
    public var font: String
    public var light: [String: String]
    public var dark: [String: String]

    public static let colors = [
        "background", "foreground", "primary", "primary-foreground", "muted", "muted-foreground", "destructive",
        "border", "input", "ring",
    ]
    public static let fonts = ["system", "maple-mono"]

    /// Whether the page loads its font from ui.zyx.tw, which the page's CSP then allows.
    public var webFont: Bool { font == "maple-mono" }

    public static func read(_ file: String) throws -> Theme {
        guard let data = FileManager.default.contents(atPath: file) else { throw Problem.unreadable(file) }
        return try parse(data, file: file)
    }

    public static func parse(_ data: Data, file: String = "theme") throws -> Theme {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Problem.notTheme(file) }
        if let key = object.keys.first(where: { !["font", "colors"].contains($0) }) { throw Problem.unknown(file, key) }
        let font = object["font"] as? String ?? "system"
        guard fonts.contains(font) else { throw Problem.badFont(file, font) }
        let sets = object["colors"] as? [String: Any] ?? [:]
        if let key = sets.keys.first(where: { !["light", "dark"].contains($0) }) { throw Problem.unknown(file, "colors.\(key)") }
        func colors(_ scheme: String) throws -> [String: String] {
            guard let raw = sets[scheme] else { return [:] }
            guard let set = raw as? [String: String] else { throw Problem.notTheme(file) }
            for (key, value) in set {
                guard Theme.colors.contains(key) else { throw Problem.unknown(file, "colors.\(scheme).\(key)") }
                // A color and nothing else: no `;` or `}` that would end the rule.
                guard value.count <= 64, value.range(of: #"^[A-Za-z0-9 .,%()/#+-]+$"#, options: .regularExpression) != nil
                else { throw Problem.badColor(file, "colors.\(scheme).\(key)") }
            }
            return set
        }
        return Theme(font: font, light: try colors("light"), dark: try colors("dark"))
    }

    /// The stylesheet the page loads after the components' own: the theme's colors as the tokens they read.
    public var css: String {
        var lines: [String] = []
        if webFont { lines.append("@import url(\"https://ui.zyx.tw/fonts/maple-mono-nf-cn.css\");") }
        let face = webFont
            ? "\"Maple Mono NF CN\""
            : "-apple-system, BlinkMacSystemFont, \"Segoe UI\", \"PingFang TC\", \"Noto Sans TC\", sans-serif"
        let code = webFont ? "\"Maple Mono NF CN\"" : "ui-monospace, SFMono-Regular, Menlo, monospace"
        func block(_ set: [String: String]) -> String {
            Theme.colors.compactMap { key in set[key].map { "--\(key): \($0);" } }.joined(separator: " ")
        }
        lines.append(":root { color-scheme: \(dark.isEmpty ? "light" : "light dark"); --font-maple-mono: \(face); "
            + "--font-maple-mono-cjk: \(face); --font-code: \(code); \(block(light)) }")
        if !dark.isEmpty { lines.append("@media (prefers-color-scheme: dark) { :root { \(block(dark)) } }") }
        return lines.joined(separator: "\n") + "\n"
    }

    public enum Problem: Error, CustomStringConvertible {
        case unreadable(String)
        case notTheme(String)
        case unknown(String, String)
        case badFont(String, String)
        case badColor(String, String)

        public var description: String {
            switch self {
            case .unreadable(let file): "cannot read the theme \(file)."
            case .notTheme(let file): "\(file) is not a theme: a JSON object with font and colors."
            case .unknown(let file, let key): "\(file): \(key) is not a theme key."
            case .badFont(let file, let font): "\(file): font \"\(font)\" is not one of \(Theme.fonts.joined(separator: ", "))."
            case .badColor(let file, let key): "\(file): \(key) is not a CSS color."
            }
        }
    }
}
