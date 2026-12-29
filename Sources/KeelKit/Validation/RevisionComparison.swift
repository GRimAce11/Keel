import Foundation

/// Which findings were not there at an earlier revision, for `check --since`.
///
/// A baseline has to survive for months in a committed file, so it counts by
/// rule and file. Here both revisions can be read, so findings are matched one
/// to one. By count alone, fixing one warning while adding another in the same
/// file reported nothing.
public enum RevisionComparison {

    /// The findings of one revision, with the source of the files they name.
    public struct Snapshot: Sendable, Equatable {
        public let diagnostics: [Diagnostic]
        let lines: [String: [String]]

        public init(diagnostics: [Diagnostic], root: URL) {
            self.diagnostics = diagnostics
            var lines: [String: [String]] = [:]
            for file in Set(diagnostics.map(CheckBaseline.file(of:))) {
                let url = root.appendingPathComponent(file)
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                lines[file] = text.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
            }
            self.lines = lines
        }
    }

    private struct Finding {
        let rule: String
        let file: String
        /// Without digits, so a count that moved does not make it new.
        let message: String
        let line: Int?
        let text: String?

        init(_ diagnostic: Diagnostic, in snapshot: Snapshot) {
            rule = diagnostic.rule
            file = CheckBaseline.file(of: diagnostic)
            message = diagnostic.message.filter { !$0.isNumber }
            let number = diagnostic.location.flatMap { $0.split(separator: ":").last }.flatMap { Int($0) }
            line = number
            let source = snapshot.lines[file] ?? []
            text = number.flatMap { source.indices.contains($0 - 1) ? source[$0 - 1] : nil }
        }

        func says(sameAs other: Finding) -> Bool {
            rule == other.rule && message == other.message && text == other.text
        }
    }

    /// The findings in `now` that match none in `earlier`. `root` is the
    /// project as it is now.
    public static func added(since earlier: Snapshot, in now: Snapshot, root: URL) -> [Diagnostic] {
        let old = earlier.diagnostics.map { Finding($0, in: earlier) }
        let new = now.diagnostics.map { Finding($0, in: now) }
        var unused = Set(old.indices)
        var matched = Set<Int>()

        func pair(_ fits: (Finding, Finding) -> Bool) {
            for index in new.indices where !matched.contains(index) {
                guard let found = unused.sorted().first(where: { fits(old[$0], new[index]) }) else { continue }
                unused.remove(found)
                matched.insert(index)
            }
        }

        // The same line, followed through the edits around it.
        var moved: [String: [Int: Int]] = [:]
        for (file, source) in now.lines {
            if let before = earlier.lines[file] { moved[file] = lineMap(from: before, to: source) }
        }
        pair { before, after in
            guard before.rule == after.rule, before.file == after.file,
                  before.message == after.message, let line = before.line, let target = after.line
            else { return false }
            return moved[before.file]?[line] == target
        }
        // Code that was moved within its file, or a finding about no line.
        pair { $0.file == $1.file && $0.says(sameAs: $1) }
        // A renamed file: the old one is gone.
        pair { before, after in
            before.says(sameAs: after)
                && !FileManager.default.fileExists(atPath: root.appendingPathComponent(before.file).path)
        }

        return now.diagnostics.indices.filter { !matched.contains($0) }.map { now.diagnostics[$0] }
    }

    /// Where each unchanged line went, by 1-based line number.
    static func lineMap(from old: [String], to new: [String]) -> [Int: Int] {
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        let kept = old.indices.filter { !removed.contains($0) }
        let landed = new.indices.filter { !inserted.contains($0) }
        return Dictionary(uniqueKeysWithValues: zip(kept, landed).map { ($0 + 1, $1 + 1) })
    }
}
