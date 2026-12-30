import Foundation
import TxWorkshopCore

/// Writes text from a transaction into a Markdown report so that it reads as
/// text: it cannot end its table or code block, or add formatting, links or
/// images of its own.
enum MarkdownText {
    /// `text` on one line, with everything Markdown or HTML would act on escaped.
    static func inline(_ text: String) -> String {
        let line = oneLine(text)
        // An underscore inside a word formats nothing.
        let hasLooseUnderscore = line.contains(/(^|[^\p{L}\p{N}])_|_($|[^\p{L}\p{N}])/)
        let special = Set((hasLooseUnderscore ? "\\`*[]<>!|~&_" : "\\`*[]<>!|~&").unicodeScalars)
        var escaped = String.UnicodeScalarView()
        for scalar in line.unicodeScalars {
            if special.contains(scalar) { escaped.append("\\") }
            escaped.append(scalar)
        }
        // A bare address is made a link by many readers.
        return String(escaped).replacing("://", with: "\\://")
    }

    /// `text` on one line as code.
    static func code(_ text: String) -> String {
        let line = oneLine(text)
        let fence = String(repeating: "`", count: longestRun(in: line) + 1)
        let padding = line.hasPrefix("`") || line.hasSuffix("`") ? " " : ""
        return "\(fence)\(padding)\(line)\(padding)\(fence)"
    }

    /// `lines` as a code block, whose fence is longer than any in them.
    static func block(_ lines: [String]) -> [String] {
        let fence = String(repeating: "`", count: max(3, (lines.map(longestRun).max() ?? 0) + 1))
        return [fence] + lines.map { DisplayText.visible($0, keepsLineBreaks: true) } + [fence]
    }

    private static func oneLine(_ text: String) -> String {
        DisplayText.visible(String(text.map { $0.isNewline || $0 == "\t" ? " " : $0 }))
    }

    private static func longestRun(in text: String) -> Int {
        text.split { $0 != "`" }.map(\.count).max() ?? 0
    }
}
