import Foundation

/// `// keel:ignore <rule> - <reason>`, written at a finding Keel has wrong.
///
/// The reason is required: an ignore nobody can argue with later is how a
/// checker quietly stops checking. It applies to its own line, or, when the
/// comment is all there is on the line, to the line below.
public struct IgnoreComment: Codable, Sendable, Equatable {

    public let rule: String
    public let reason: String
    public let line: Int
    /// Nothing but the comment is on its line.
    public let standsAlone: Bool

    /// A dash needs a space before it, or the last word of a rule's name would
    /// be read as the reason.
    private static let pattern = #"//\s*keel:ignore\s+([a-z0-9-]+)(?:\s+(?:-|—)|\s*:)\s*(\S.*?)\s*$"#

    static func find(in source: String) -> [IgnoreComment] {
        // Built only for the rare file that has one.
        guard source.contains("keel:ignore"),
              let expression = try? NSRegularExpression(pattern: Self.pattern)
        else { return [] }
        // Split by scalar: "\r\n" is one `Character`, which a split on "\n" may
        // not break.
        let lines = source.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.enumerated().compactMap { index, raw in
            let text = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            let whole = NSRange(text.startIndex..., in: text)
            guard let match = expression.firstMatch(in: text, range: whole),
                  let rule = Range(match.range(at: 1), in: text),
                  let reason = Range(match.range(at: 2), in: text)
            else { return nil }
            return IgnoreComment(
                rule: String(text[rule]),
                reason: String(text[reason]),
                line: index + 1,
                standsAlone: text.hasPrefix("//")
            )
        }
    }

    /// Whether this comment is written at `line` for `rule`.
    func covers(rule: String, line: Int) -> Bool {
        self.rule == rule && (line == self.line || (standsAlone && line == self.line + 1))
    }

    /// Sorts findings into those to report and a count of those a comment
    /// covers. A finding with no line cannot carry a comment.
    static func apply(
        _ files: [FileAnalysis],
        to diagnostics: [Diagnostic]
    ) -> (remaining: [Diagnostic], ignored: Int) {
        let comments = Dictionary(
            files.filter { !$0.ignoreComments.isEmpty }.map { ($0.path, $0.ignoreComments) },
            uniquingKeysWith: { $0 + $1 }
        )
        let remaining = diagnostics.filter { diagnostic in
            guard let location = diagnostic.location,
                  let colon = location.lastIndex(of: ":"),
                  let line = Int(location[location.index(after: colon)...]),
                  let inFile = comments[String(location[..<colon])]
            else { return true }
            return !inFile.contains { $0.covers(rule: diagnostic.rule, line: line) }
        }
        return (remaining, diagnostics.count - remaining.count)
    }
}
