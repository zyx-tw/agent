import Foundation

/// The blocks of a Markdown text, as far as a chat page draws them. Inline
/// marks (bold, code, links) stay in each block's text for the view to read.
public enum Markdown {
    public enum Block: Equatable, Sendable {
        case paragraph(String)
        case heading(level: Int, text: String)
        /// A list item: its marker ("•" or "1."), how deep it is nested, its words.
        case item(marker: String, depth: Int, text: String)
        case code(String)
        case quote(String)
        case rule
        case table([[String]])
    }

    public static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var fence: [String]?
        var table: [[String]] = []

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            if !table.isEmpty { blocks.append(.table(table)) }
            paragraph = []
            table = []
        }

        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if fence != nil {
                if trimmed.hasPrefix("```") {
                    blocks.append(.code(fence!.joined(separator: "\n")))
                    fence = nil
                } else {
                    fence!.append(line)
                }
                continue
            }
            if trimmed.hasPrefix("```") {
                flush()
                fence = []
            } else if trimmed.isEmpty {
                flush()
            } else if trimmed.hasPrefix("|"), trimmed.count > 1 {
                if !paragraph.isEmpty { flush() }
                let cells = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                    .components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                // The line of dashes under the header is not a row.
                if !cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } }) { table.append(cells) }
            } else if let heading = heading(trimmed) {
                flush()
                blocks.append(heading)
            } else if trimmed.count >= 3, Set(trimmed).count == 1, "-*_".contains(trimmed.first!) {
                flush()
                blocks.append(.rule)
            } else if let item = item(line) {
                flush()
                blocks.append(item)
            } else if trimmed.hasPrefix(">") {
                flush()
                let words = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                if case .quote(let before)? = blocks.last {
                    blocks[blocks.count - 1] = .quote(before + "\n" + words)
                } else {
                    blocks.append(.quote(words))
                }
            } else if paragraph.isEmpty, table.isEmpty, line.hasPrefix(" "),
                      case .item(let marker, let depth, let before)? = blocks.last {
                // An indented line right under an item carries the item on.
                blocks[blocks.count - 1] = .item(marker: marker, depth: depth, text: before + "\n" + trimmed)
            } else {
                if !table.isEmpty { flush() }
                paragraph.append(trimmed)
            }
        }
        if let fence { blocks.append(.code(fence.joined(separator: "\n"))) }
        flush()
        return blocks
    }

    /// The words of a Markdown text with its marks taken out, as a notification shows them: one line per block,
    /// a list item keeping its marker, a code block its code, a rule nothing.
    public static func plain(_ text: String) -> String {
        blocks(text).compactMap { block -> String? in
            switch block {
            case .paragraph(let words), .heading(_, let words), .quote(let words): unmark(words)
            case .item(let marker, _, let words): marker + " " + unmark(words)
            case .code(let code): code
            case .rule: nil
            case .table(let rows): rows.map { $0.map(unmark).joined(separator: " ") }.joined(separator: "\n")
            }
        }.joined(separator: "\n")
    }

    /// The inline marks, each replaced by the words it holds: pictures and links keep their text, code its code.
    private static let inline: [(NSRegularExpression, String)] = [
        (#"!\[([^\]]*)\]\([^)]*\)"#, "$1"),
        (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),
        (#"`([^`]+)`"#, "$1"),
        (#"\*\*(.+?)\*\*"#, "$1"),
        (#"(?<!\w)__(.+?)__(?!\w)"#, "$1"),
        (#"~~(.+?)~~"#, "$1"),
        (#"(?<![\w*])\*(?![\s*])(.+?)(?<![\s*])\*(?![\w*])"#, "$1"),
        // Only a whole-word underscore: snake_case stays as it is.
        (#"(?<![\w_])_(?![\s_])(.+?)(?<![\s_])_(?![\w_])"#, "$1"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    private static func unmark(_ words: String) -> String {
        inline.reduce(words) { text, mark in
            mark.0.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: mark.1)
        }
    }

    private static func heading(_ line: String) -> Block? {
        let marks = line.prefix { $0 == "#" }.count
        guard (1...6).contains(marks), line.dropFirst(marks).first == " " else { return nil }
        return .heading(level: marks, text: line.dropFirst(marks).trimmingCharacters(in: .whitespaces))
    }

    private static func item(_ line: String) -> Block? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let rest = line.drop { $0 == " " || $0 == "\t" }
        let depth = min(indent / 2, 3)
        if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " {
            return .item(marker: "•", depth: depth, text: rest.dropFirst(2).trimmingCharacters(in: .whitespaces))
        }
        let digits = rest.prefix { $0.isNumber }
        let after = rest.dropFirst(digits.count)
        guard (1...3).contains(digits.count), let mark = after.first, mark == "." || mark == ")",
              after.dropFirst().first == " " else { return nil }
        return .item(marker: "\(digits).", depth: depth, text: after.dropFirst(2).trimmingCharacters(in: .whitespaces))
    }
}
