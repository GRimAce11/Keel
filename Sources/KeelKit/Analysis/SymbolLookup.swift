import Foundation

/// Where a type is declared, and the handful of facts an agent would otherwise
/// open the file to learn.
///
/// The question an agent asks most often in the middle of a task is "where is
/// `ProfileViewModel`?". Answered with a text search and a file read, that
/// costs the whole file; answered here, it costs a few lines, and the lines
/// come from the declaration Keel parsed rather than from every place the name
/// happens to appear in a string or a comment.
public struct SymbolLookup {

    public let model: ProjectModel

    /// The most near-misses offered when nothing matches exactly.
    static let suggestionLimit = 8

    public init(model: ProjectModel) {
        self.model = model
    }

    // MARK: - Result

    public struct Match: Codable, Sendable, Equatable {
        public let name: String
        public let kind: String
        public let location: String
        public let role: String?
        /// "from the code" or "from naming", for the role.
        public let roleBasis: String?
        public let feature: String?
        public let layer: String?
        public let module: String?
        public let inherits: [String]
        public let attributes: [String]
        public let memberCount: Int
        public let extensions: [String]
        /// Project types that refer to this one, and that this one refers to.
        public let usedBy: [String]
        public let uses: [String]
        /// `path:line` in files that write the name where Keel tied nothing
        /// to the type, so `usedBy` may be short of them.
        public let unmatched: [String]
        /// Whether the declaration sits in test sources.
        public let isTest: Bool
    }

    public struct Result: Codable, Sendable, Equatable {
        public let query: String
        public let matches: [Match]
        /// Offered only when nothing matched exactly.
        public let suggestions: [String]
    }

    // MARK: - Lookup

    public func find(_ query: String) -> Result {
        let declared = model.analysis.declaredTypes
        let exact = declared.filter { Self.matches($0.name, query) }
        let matches = exact.map(match)

        var suggestions: [String] = []
        if matches.isEmpty {
            let needle = query.lowercased()
            let names = Set(declared.map(\.name))
            suggestions = names
                .filter { name in
                    let lower = name.lowercased()
                    return lower.contains(needle) || needle.contains(lower)
                        || Self.distance(lower, needle) <= max(2, needle.count / 4)
                        // A typo at the start of a longer name: `Profle`, `ProfileView`.
                        || (needle.count >= 4 && Self.distance(String(lower.prefix(needle.count + 1)), needle) <= 1)
                }
                .sorted { left, right in
                    // Closest in length first: `Profile` suggests
                    // `ProfileView` before `ProfileSettingsSectionHeader`.
                    let l = abs(left.count - query.count), r = abs(right.count - query.count)
                    return l != r ? l < r : left < right
                }
            suggestions = Array(suggestions.prefix(Self.suggestionLimit))
        }

        return Result(query: query, matches: matches, suggestions: suggestions)
    }

    /// `Inner` finds `Outer.Inner` as well as a top-level `Inner`, since an
    /// agent rarely knows which a name is nested in. A qualified query has to
    /// match in full.
    static func matches(_ name: String, _ query: String) -> Bool {
        if name == query { return true }
        guard !query.contains(".") else { return false }
        return name.hasSuffix("." + query)
    }

    private func match(_ declaration: TypeDeclaration) -> Match {
        let graph = model.typeGraph
        let node = graph.nodes.first { $0.name == declaration.name && $0.path == declaration.path }
        let isTest = SourceAnalysis.isTestPath(declaration.path)
        let id = TypeID(name: declaration.name, path: declaration.path)

        let extensions = model.analysis.types
            .filter { $0.kind == .extensionOf && $0.name == declaration.name }
            .map { "\($0.path):\($0.line)" }

        // The graph is production code only. A test type has no edges there,
        // and saying "used by nothing" about it would be wrong rather than
        // merely incomplete, so its lists are left empty and `isTest` says why.
        let usedBy = isTest ? [] : Self.uniqueSorted(graph.references.filter { $0.possibleToIDs.contains(id) }.map(\.from), excluding: declaration.name)
        let uses = isTest ? [] : Self.uniqueSorted(graph.references.filter { $0.fromID == id }.map(\.to), excluding: declaration.name)

        return Match(
            name: declaration.name,
            kind: model.platform == .android ? Self.kotlinKind(declaration.kind) : declaration.kind.displayName,
            location: "\(declaration.path):\(declaration.line)",
            role: node.flatMap { $0.role == .other ? nil : $0.role.displayName },
            roleBasis: node.flatMap { $0.role == .other ? nil : $0.roleSupport.displayName },
            feature: node?.owner.feature,
            layer: node?.owner.layer,
            module: node?.owner.module,
            inherits: declaration.inheritedTypes,
            attributes: declaration.attributes,
            memberCount: declaration.memberCount,
            extensions: extensions,
            usedBy: usedBy,
            uses: uses,
            unmatched: isTest ? [] : UnmatchedMentions(model: model).locations(of: declaration.name),
            isTest: isTest
        )
    }

    /// Edit distance, so a typo such as `Profle` still finds `Profile`.
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }

    /// Kotlin's words for the same kinds.
    static func kotlinKind(_ kind: TypeDeclaration.Kind) -> String {
        switch kind {
        case .protocolType: return "interface"
        case .enumeration: return "enum class"
        case .function: return "composable function"
        default: return kind.displayName
        }
    }

    static func uniqueSorted(_ names: [String], excluding own: String) -> [String] {
        Array(Set(names).subtracting([own])).sorted()
    }

    // MARK: - Text

    /// The most related type names printed before the rest are counted.
    static let relatedLimit = 8

    public func text(for results: [Result]) -> String {
        results.map(text).joined(separator: "\n\n") + "\n"
    }

    private func text(_ result: Result) -> String {
        guard !result.matches.isEmpty else {
            var line = "\(result.query): no type of that name is declared in this project."
            if !result.suggestions.isEmpty {
                line += "\n  Did you mean: " + result.suggestions.joined(separator: ", ")
            }
            return line
        }

        return result.matches.map { match in
            var head = "\(match.name)  \(match.kind)"
            if let role = match.role, let basis = match.roleBasis { head += " · \(role) (\(basis))" }
            let place = [match.feature.map { "feature \($0)" }, match.layer.map { "layer \($0)" }, match.module.map { "module \($0)" }]
                .compactMap { $0 }
            if !place.isEmpty { head += " · " + place.joined(separator: ", ") }
            if match.isTest { head += " · test source" }

            var lines = [head, "  declared    \(match.location)"]
            if !match.attributes.isEmpty {
                lines.append("  attributes  " + match.attributes.map { "@\($0)" }.joined(separator: " "))
            }
            if !match.inherits.isEmpty { lines.append("  inherits    " + match.inherits.joined(separator: ", ")) }
            lines.append("  members     \(match.memberCount)")
            for location in match.extensions { lines.append("  extended    \(location)") }
            if !match.isTest {
                lines.append("  used by     " + Self.summary(match.usedBy))
                lines.append("  uses        " + Self.summary(match.uses))
            }
            if !match.unmatched.isEmpty {
                let limit = UnmatchedMentions.shownLimit
                let hidden = match.unmatched.count - min(match.unmatched.count, limit)
                lines.append("  unmatched   " + match.unmatched.prefix(limit).joined(separator: ", ")
                    + (hidden > 0 ? ", and \(hidden) more" : ""))
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    static func summary(_ names: [String]) -> String {
        guard !names.isEmpty else { return "no project types" }
        let shown = names.prefix(relatedLimit).joined(separator: ", ")
        let hidden = names.count - min(names.count, relatedLimit)
        return "\(Prose.count(names.count, "type")): \(shown)" + (hidden > 0 ? ", and \(hidden) more" : "")
    }
}
