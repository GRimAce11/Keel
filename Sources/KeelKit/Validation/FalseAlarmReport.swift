import Foundation

/// A report of a finding somebody believes is wrong, safe to paste into a
/// public issue.
///
/// Nothing from the project is printed by name. Messages and details are left
/// out, because they quote the project; the code is printed with every word
/// that is not Swift, Kotlin or a well-known framework name replaced, and with
/// strings and comments removed. An unknown word is always replaced, so the
/// list of known ones can only be too short.
public struct FalseAlarmReport {

    public let model: ProjectModel
    public let diagnostic: Diagnostic

    public init(model: ProjectModel, diagnostic: Diagnostic) {
        self.model = model
        self.diagnostic = diagnostic
    }

    public func text() -> String {
        var names: [String: String] = [:]
        var lines = [
            "Keel \(KeelVersion.current) · \(Self.host) · \(model.platform.displayName) project",
            "Rule: \(diagnostic.rule) (\(diagnostic.severity.displayName))",
        ]
        if let rule = CheckRules.rule(diagnostic.rule) { lines.append("Looks for: \(rule.summary)") }

        let locations = ([diagnostic.location].compactMap { $0 } + diagnostic.evidence.map(\.location))
        var seen: Set<String> = []
        var files: [String: Int] = [:]
        for location in locations where seen.insert(location).inserted {
            guard let (path, line) = Self.split(location), let code = excerpt(path, line, &names) else { continue }
            let number = files[path] ?? files.count + 1
            files[path] = number
            lines += ["", "File \(number), line \(line):", "```", code, "```"]
        }
        if files.isEmpty { lines += ["", "The finding is not about a line of source."] }

        lines += ["", "Why I think it is wrong: "]
        return lines.joined(separator: "\n") + "\n"
    }

    private static var host: String {
        #if os(macOS)
        return "macOS"
        #else
        return "Linux"
        #endif
    }

    private static func split(_ location: String) -> (String, Int)? {
        guard let colon = location.lastIndex(of: ":"),
              let line = Int(location[location.index(after: colon)...])
        else { return nil }
        return (String(location[..<colon]), line)
    }

    /// The flagged line and two either side, under the declaration they sit in.
    private func excerpt(_ path: String, _ line: Int, _ names: inout [String: String]) -> String? {
        guard path.hasSuffix(".swift") || path.hasSuffix(".kt") else { return nil }
        let file = path.hasPrefix("/")
            ? URL(fileURLWithPath: path)
            : URL(fileURLWithPath: model.rootPath).appendingPathComponent(path)
        guard let source = try? String(contentsOf: file, encoding: .utf8) else { return nil }

        // The whole file is anonymised first: a comment or a string may have
        // opened far above the lines shown.
        let code = Self.anonymise(source, names: &names).components(separatedBy: "\n")
        guard line >= 1, line <= code.count else { return nil }

        let first = max(0, line - 3)
        let last = min(code.count, line + 2)
        var shown = Array(code[first..<last])

        let declarations: Set<String> = ["class", "struct", "enum", "actor", "protocol", "extension", "interface", "object"]
        if let outer = code[..<first].last(where: { text in
            !declarations.isDisjoint(with: text.split(whereSeparator: { !$0.isLetter }).map(String.init))
        }) {
            shown = [outer, "    …"] + shown
        }
        return shown.joined(separator: "\n")
    }

    /// Replaces unknown words, empties strings and drops comments, keeping the
    /// line count. `names` keeps one placeholder per word across a report.
    static func anonymise(_ source: String, names: inout [String: String]) -> String {
        let text = Array(source)
        var out = ""
        var index = 0

        func starts(_ prefix: String, at offset: Int) -> Bool {
            var position = offset
            for character in prefix {
                guard position < text.count, text[position] == character else { return false }
                position += 1
            }
            return true
        }

        /// Passes over a string or a comment, keeping only its line breaks.
        func skip(to end: String, from start: Int, escapes: Bool) {
            var position = start
            while position < text.count, !starts(end, at: position) {
                if escapes, text[position] == "\\" { position += 1 }
                if position < text.count, text[position].isNewline { out.append("\n") }
                position += 1
            }
            index = min(text.count, position + end.count)
        }

        while index < text.count {
            let character = text[index]

            var hashes = 0
            while index + hashes < text.count, text[index + hashes] == "#" { hashes += 1 }

            if starts("//", at: index) {
                while index < text.count, !text[index].isNewline { index += 1 }
            } else if starts("/*", at: index) {
                skip(to: "*/", from: index + 2, escapes: false)
            } else if starts("\"", at: index + hashes) {
                let quote = starts("\"\"\"", at: index + hashes) ? "\"\"\"" : "\""
                let marks = String(repeating: "#", count: hashes)
                out += "\"…\""
                skip(to: quote + marks, from: index + hashes + quote.count, escapes: hashes == 0)
            } else if character == "'" {
                out += "'…'"
                skip(to: "'", from: index + 1, escapes: true)
            } else if character.isLetter || character == "_" || character.isNumber {
                var end = index
                while end < text.count, text[end].isLetter || text[end].isNumber || text[end] == "_" { end += 1 }
                let word = String(text[index..<end])
                if character.isNumber {
                    out += "0"
                } else if word == "_" || Self.known.contains(word) {
                    out += word
                } else if let placeholder = names[word] {
                    out += placeholder
                } else {
                    let kind = character.isUppercase ? "Type" : "name"
                    let placeholder = "\(kind)\(names.count + 1)"
                    names[word] = placeholder
                    out += placeholder
                }
                index = end
            } else {
                // A grapheme of "\r\n" is one newline character here.
                out += character.isNewline ? "\n" : String(character)
                index += 1
            }
        }
        return out
    }

    /// Words of the languages and their best-known frameworks.
    private static let known: Set<String> = Set("""
        actor any as associatedtype async await break case catch class continue default defer deinit do else
        enum extension fallthrough false fileprivate final for func get guard if import in init inout internal
        is lazy let mutating nil nonisolated open operator override private protocol public repeat rethrows
        return self Self set some static struct subscript super switch throw throws true try typealias unowned
        var weak where while willSet didSet convenience required indirect
        fun val object interface when this null suspend data sealed companion lateinit by const
        Any AnyObject Array Bool Character Data Date Dictionary Double Error Float Int Never Optional Result
        Set String Task URL URLSession UUID Void Codable Decodable Encodable Equatable Hashable Identifiable
        Sendable MainActor Observable ObservableObject Published Observation Foundation SwiftUI UIKit Combine
        SwiftData CoreData Testing XCTest View Text Button List State StateObject ObservedObject
        EnvironmentObject Environment Binding Bindable Model Query ModelContext ModelContainer
        UIView UIViewController NotificationCenter UserDefaults DispatchQueue
        ViewModel StateFlow MutableStateFlow LiveData Composable Unit Flow Context Activity Fragment
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}
