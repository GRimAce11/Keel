import Foundation
import SwiftParser
import SwiftSyntax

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
        let root: URL
        /// For each line of a Swift file, the types and members it is written inside.
        let scopes: [String: [String]]

        /// Locations are relative to where the project is, which in a monorepo
        /// is not the folder `check` was run in.
        public init(diagnostics: [Diagnostic], of model: ProjectModel) {
            self.init(diagnostics: diagnostics, root: URL(fileURLWithPath: model.rootPath))
        }

        init(diagnostics: [Diagnostic], root: URL) {
            self.diagnostics = diagnostics
            self.root = root
            var lines: [String: [String]] = [:]
            var scopes: [String: [String]] = [:]
            for file in Set(diagnostics.map(CheckBaseline.file(of:))) {
                let url = root.appendingPathComponent(file)
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                // By scalar: `\r\n` is one `Character`, which "\n" does not split.
                lines[file] = text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                if file.hasSuffix(".swift") { scopes[file] = DeclarationScopes.byLine(text) }
            }
            self.lines = lines
            self.scopes = scopes
        }
    }

    private struct Finding {
        let rule: String
        let file: String
        /// Without counts, so one that moved does not make it new. Digits in a
        /// name, as in `Dev2`, stay.
        let message: String
        /// The chain, for a finding about how one thing reaches another.
        let chain: [String]?
        let line: Int?
        let text: String?
        /// Tells apart two lines that read alike in different types or members.
        let scope: String?

        init(_ diagnostic: Diagnostic, in snapshot: Snapshot) {
            rule = diagnostic.rule
            file = CheckBaseline.file(of: diagnostic)
            message = diagnostic.message.replacingOccurrences(
                of: #"\b[0-9]+\b"#, with: "", options: .regularExpression
            )
            chain = diagnostic.path
            let number = diagnostic.location.flatMap { $0.split(separator: ":").last }.flatMap { Int($0) }
            line = number
            let source = snapshot.lines[file] ?? []
            text = number.flatMap { source.indices.contains($0 - 1) ? source[$0 - 1] : nil }
            let within = snapshot.scopes[file] ?? []
            scope = number.flatMap { within.indices.contains($0 - 1) ? within[$0 - 1] : nil }
        }

        var words: Set<Substring> {
            Set(message.split { !$0.isLetter && !$0.isNumber && $0 != "_" })
        }

        func says(sameAs other: Finding) -> Bool {
            rule == other.rule && message == other.message && text == other.text && scope == other.scope
        }
    }

    /// The findings in `now` that match none in `earlier`.
    public static func added(since earlier: Snapshot, in now: Snapshot) -> [Diagnostic] {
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

        // A diff can keep a moved block and move the lines around it, so a line
        // it followed may now be somewhere else. If where it was is still in
        // the file, this is other code; if not, that was renamed.
        func stayed(_ before: Finding, _ after: Finding) -> Bool {
            before.scope == after.scope || !(now.scopes[after.file]?.contains(before.scope ?? "") ?? false)
        }

        // The same line, followed through the edits around it.
        var moved: [String: [Int: Int]] = [:]
        for (file, source) in now.lines {
            if let before = earlier.lines[file] { moved[file] = lineMap(from: before, to: source) }
        }
        pair { before, after in
            guard before.rule == after.rule, before.file == after.file,
                  before.message == after.message, let line = before.line, let target = after.line,
                  stayed(before, after)
            else { return false }
            return moved[before.file]?[line] == target
        }
        // An unchanged line with the same rule, worded differently because part
        // of what it named is gone. Anything newly named makes it a new finding.
        pair { before, after in
            guard before.rule == after.rule, before.file == after.file, before.chain == nil, after.chain == nil,
                  let line = before.line, let target = after.line, after.words.isSubset(of: before.words),
                  stayed(before, after)
            else { return false }
            return moved[before.file]?[line] == target
        }
        // Code that was moved within its file, or a finding about no line.
        pair { $0.file == $1.file && $0.says(sameAs: $1) }
        // A renamed file: the old one is gone.
        pair { before, after in
            before.says(sameAs: after)
                && !FileManager.default.fileExists(atPath: now.root.appendingPathComponent(before.file).path)
        }
        // A line that was edited where it stands.
        pair { before, after in
            guard before.rule == after.rule, before.file == after.file, before.message == after.message,
                  before.scope == after.scope, let line = before.line, let target = after.line,
                  let map = moved[before.file], map[line] == nil
            else { return false }
            let above = map.keys.filter { $0 < line }.max().flatMap { map[$0] } ?? 0
            let below = map.keys.filter { $0 > line }.min().flatMap { map[$0] } ?? .max
            return above < target && target < below
        }
        // A chain is the same chain wherever its first evidence now is.
        pair { before, after in
            before.chain != nil && before.chain == after.chain && before.rule == after.rule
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

/// The names of the types and members around each line. Locals are left out.
private final class DeclarationScopes: SyntaxAnyVisitor {

    private var found: [(name: String, start: Int, end: Int)] = []
    private var converter: SourceLocationConverter!

    static func byLine(_ source: String) -> [String] {
        let tree = Parser.parse(source: source)
        let visitor = DeclarationScopes(viewMode: .sourceAccurate)
        let converter = SourceLocationConverter(fileName: "", tree: tree)
        visitor.converter = converter
        visitor.walk(tree)

        var lines = Array(repeating: "", count: converter.location(for: tree.endPosition).line)
        // Outermost first, as they were visited.
        for declaration in visitor.found {
            for line in declaration.start...declaration.end where lines.indices.contains(line - 1) {
                lines[line - 1] += declaration.name + "."
            }
        }
        return lines
    }

    override func visitAny(_ node: Syntax) -> SyntaxVisitorContinueKind {
        let name = node.as(StructDeclSyntax.self)?.name.text
            ?? node.as(ClassDeclSyntax.self)?.name.text
            ?? node.as(ActorDeclSyntax.self)?.name.text
            ?? node.as(EnumDeclSyntax.self)?.name.text
            ?? node.as(ExtensionDeclSyntax.self)?.extendedType.trimmedDescription
            ?? memberName(node)
        if let name {
            found.append((
                name,
                converter.location(for: node.positionAfterSkippingLeadingTrivia).line,
                converter.location(for: node.endPositionBeforeTrailingTrivia).line
            ))
        }
        return .visitChildren
    }

    /// The name of a property or function of a type or of the file.
    private func memberName(_ node: Syntax) -> String? {
        let isMember = node.parent?.is(MemberBlockItemSyntax.self) == true
            || node.parent?.parent?.parent?.is(SourceFileSyntax.self) == true
        guard isMember else { return nil }
        if node.is(InitializerDeclSyntax.self) { return "init" }
        if node.is(DeinitializerDeclSyntax.self) { return "deinit" }
        if node.is(SubscriptDeclSyntax.self) { return "subscript" }
        return node.as(FunctionDeclSyntax.self)?.name.text
            ?? node.as(VariableDeclSyntax.self)?.bindings.first?.pattern.trimmedDescription
    }
}
