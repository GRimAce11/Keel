import Foundation

/// What a change to a type, or to a file, can reach.
///
/// An agent about to change `APIClient` wants to know what else it should look
/// at. Answered by searching for the name, that means opening every file the
/// search turns up; answered here, it is the list of project types that refer
/// to it, each with the line that does, then the types that depend on *those*,
/// and the features all of them belong to.
///
/// It reads the type graph, so it carries the graph's limits and says so:
/// references are mentions in source, not calls observed at runtime. The graph
/// is production code only; tests are matched against it separately, and a
/// test listed is one that names something the change reaches, which is not
/// the same as one that exercises the change.
public struct ImpactAnalysis {

    public let model: ProjectModel

    /// How many levels past the direct dependents to follow. Two is where the
    /// list stops being a set of files to read and becomes most of the app.
    public let depth: Int

    public init(model: ProjectModel, depth: Int = 2) {
        self.model = model
        self.depth = max(1, depth)
    }

    // MARK: - Result

    public struct Dependent: Codable, Sendable, Equatable {
        public let name: String
        public let feature: String?
        /// How it refers to the target: "property", "init parameter"…
        public let how: [String]
        /// The first line that does, to open if anything is.
        public let location: String
        /// False when the reference reached the target only by a name several
        /// declarations share.
        public let certain: Bool
    }

    public struct ProtocolReach: Codable, Sendable, Equatable {
        public let `protocol`: String
        public let dependents: [String]
    }

    /// A test file that mentions something the change reaches.
    public struct Test: Codable, Sendable, Equatable {
        /// The first such mention.
        public let location: String
        /// The targets it names, or else the nearest dependents it names.
        public let mentions: [String]
        /// True when it names a target itself.
        public let direct: Bool
        /// True when it names neither a target nor anything that uses one
        /// directly or through a protocol. The text only counts these: for a
        /// type much depends on, they are most of the test suite.
        public let distant: Bool
    }

    public struct Result: Codable, Sendable, Equatable {
        public let query: String
        /// The types the query resolved to, with where each is declared.
        public let targets: [String]
        public let direct: [Dependent]
        /// Types reached through the direct dependents, by level.
        public let indirect: [[String]]
        /// For each protocol the project declares and a target conforms to,
        /// the types that hold the protocol rather than the target. They
        /// reach the target at runtime whenever it is the conformance passed
        /// in, which in an app wired through protocols is most of its users.
        public let viaProtocols: [ProtocolReach]
        public let features: [String]
        /// Test files naming anything reached: those naming a target first,
        /// the distant ones last.
        public let tests: [Test]
        /// Whether the project has any test file for `tests` to come from.
        public let hasTests: Bool
        /// `path:line` in files that write a target's name where Keel tied
        /// nothing to it.
        public let unmatched: [String]
        /// `keel check` findings already in the target's files.
        public let findings: [Diagnostic]
        public let suggestions: [String]
    }

    // MARK: - Analysis

    public func analyse(_ query: String) -> Result {
        let graph = model.typeGraph
        let targets = resolve(query)
        guard !targets.isEmpty else {
            return Result(
                query: query, targets: [], direct: [], indirect: [], viaProtocols: [], features: [],
                tests: [], hasTests: false, unmatched: [], findings: [],
                suggestions: SymbolLookup(model: model).find(query).suggestions
            )
        }

        let targetNames = Set(targets.map(\.name))
        let targetIDs = Set(targets.map(\.id))
        let nodes = Dictionary(graph.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func reaching(_ ids: Set<TypeID>) -> [TypeReference] {
            graph.references.filter { !ids.isDisjoint(with: $0.possibleToIDs) }
        }

        // Direct: one row per referring type, every way it refers, first line.
        let incoming = reaching(targetIDs).filter { !targetIDs.contains($0.fromID) }
        let byType = Dictionary(grouping: incoming, by: \.fromID)
        let direct = byType.map { id, references -> Dependent in
            let sorted = references.sorted { ($0.file, $0.line) < ($1.file, $1.line) }
            var kinds: [String] = []
            for reference in sorted where !kinds.contains(reference.kind.displayName) {
                kinds.append(reference.kind.displayName)
            }
            return Dependent(
                name: id.name,
                feature: nodes[id]?.owner.feature,
                how: kinds,
                location: sorted[0].location,
                certain: sorted.contains { $0.support == .observed }
            )
        }
        .sorted { ($0.feature ?? "", $0.name, $0.location) < ($1.feature ?? "", $1.name, $1.location) }

        // Indirect: breadth-first over whoever refers to the previous level.
        var seen = targetIDs.union(byType.keys)
        var frontier = Set(byType.keys)
        var indirect: [[String]] = []
        var level = 1
        while level < depth, !frontier.isEmpty {
            let next = Set(reaching(frontier).map(\.fromID)).subtracting(seen)
            guard !next.isEmpty else { break }
            indirect.append(Set(next.map(\.name)).sorted())
            seen.formUnion(next)
            frontier = next
            level += 1
        }

        // Protocols named on a target's declaration that the project declares
        // itself. A test double is not in the graph, so it cannot appear here.
        let declaredProtocols = Set(graph.nodes.filter { $0.kind == .protocolType }.map(\.name))
        let conformed = Set(model.analysis.declaredTypes
            .filter { declaration in targets.contains { $0.name == declaration.name && $0.path == declaration.path } }
            .flatMap(\.inheritedTypes))
            .intersection(declaredProtocols)
            .subtracting(targetNames)
        var throughProtocols: Set<TypeID> = []
        let viaProtocols = conformed.sorted().compactMap { name -> ProtocolReach? in
            let users = Set(graph.references(to: name).map(\.fromID))
                .subtracting(seen)
                // Other conformances are siblings, not users.
                .subtracting(graph.references(to: name).filter { $0.kind == .conformance || $0.kind == .inheritsOrConforms }.map(\.fromID))
            throughProtocols.formUnion(users)
            return users.isEmpty ? nil : ProtocolReach(protocol: name, dependents: Set(users.map(\.name)).sorted())
        }

        let reached = seen.subtracting(targetIDs).union(throughProtocols)
        let features = Set(reached.compactMap { nodes[$0]?.owner.feature }).sorted()

        let files = Set(targets.map(\.path))
        let findings = ProjectChecker(model: model).check()
            .filter { diagnostic in
                guard let location = diagnostic.location else { return false }
                let file = location.split(separator: ":").first.map(String.init) ?? location
                return files.contains(file)
            }
            .ordered()

        return Result(
            query: query,
            targets: targets.map { "\($0.name) (\($0.location))" },
            direct: direct,
            indirect: indirect,
            viaProtocols: viaProtocols,
            features: features,
            tests: tests(
                naming: targetNames,
                near: Set(direct.map(\.name) + viaProtocols.flatMap(\.dependents)),
                further: Set(indirect.flatMap { $0 })
            ),
            hasTests: model.analysis.files.contains { SourceAnalysis.isTestPath($0.path) },
            unmatched: Set(targetNames.flatMap(UnmatchedMentions(model: model).locations)).sorted(),
            findings: findings,
            suggestions: []
        )
    }

    private func tests(naming targets: Set<String>, near: Set<String>, further: Set<String>) -> [Test] {
        let reached = targets.union(near).union(further)
        let relevant = model.testReferences.filter { reached.contains($0.to) }
        return Dictionary(grouping: relevant, by: \.file).map { _, references -> Test in
            let onTarget = references.filter { targets.contains($0.to) }
            let onNear = references.filter { near.contains($0.to) }
            let shown = !onTarget.isEmpty ? onTarget : !onNear.isEmpty ? onNear : references
            return Test(
                location: shown.min { $0.line < $1.line }!.location,
                mentions: Set(shown.map(\.to)).sorted(),
                direct: !onTarget.isEmpty,
                distant: onTarget.isEmpty && onNear.isEmpty
            )
        }
        .sorted { (Self.rank($0), $0.location) < (Self.rank($1), $1.location) }
    }

    private static func rank(_ test: Test) -> Int {
        test.direct ? 0 : test.distant ? 2 : 1
    }

    /// A type name, or a path to a Swift file — absolute, relative to the
    /// working directory, or relative to the project.
    func resolve(_ query: String) -> [TypeNode] {
        let nodes = model.typeGraph.nodes
        if query.hasSuffix(".swift") {
            let relative = relativePath(query)
            return nodes.filter { $0.path == relative || $0.path.hasSuffix("/" + relative) }
        }
        return nodes.filter { SymbolLookup.matches($0.name, query) }
    }

    private func relativePath(_ query: String) -> String {
        let root = URL(fileURLWithPath: model.rootPath).standardizedFileURL.path
        let absolute = query.hasPrefix("/")
            ? URL(fileURLWithPath: query).standardizedFileURL.path
            : URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent(query).standardizedFileURL.path
        if absolute.hasPrefix(root + "/"), FileManager.default.fileExists(atPath: absolute) {
            return String(absolute.dropFirst(root.count + 1))
        }
        return query.hasPrefix("./") ? String(query.dropFirst(2)) : query
    }

    // MARK: - Text

    /// Direct dependents listed in full before the rest are counted.
    static let directLimit = 40
    static let indirectLimit = 20
    static let testLimit = 20

    public func text(for result: Result) -> String {
        guard !result.targets.isEmpty else {
            var line = "\(result.query): no type or Swift file of that name in this project's production code."
            if !result.suggestions.isEmpty {
                line += "\n  Did you mean: " + result.suggestions.joined(separator: ", ")
            }
            return line + "\n"
        }

        var lines = ["Changing " + Prose.list(result.targets)]
        if result.direct.isEmpty && result.viaProtocols.isEmpty {
            lines.append("  Nothing else in the project's production code refers to it.")
        } else if result.direct.isEmpty {
            lines.append("  Nothing refers to it by name; it is reached through its protocols, below.")
        } else {
            let reach = "\(Prose.count(result.direct.count, "type")) \(result.direct.count == 1 ? "refers" : "refer") to \(result.targets.count == 1 ? "it" : "them") directly"
                + (result.indirect.isEmpty ? "" : ", \(result.indirect.reduce(0) { $0 + $1.count }) more through them")
                + (result.features.isEmpty ? "." : ", across \(Prose.count(result.features.count, "feature")): \(result.features.joined(separator: ", ")).")
            lines.append("  " + reach)
        }

        if !result.direct.isEmpty {
            lines.append("")
            lines.append("DIRECT")
            let width = min(result.direct.map(\.name.count).max() ?? 0, 40)
            for dependent in result.direct.prefix(Self.directLimit) {
                let name = dependent.name.padding(toLength: max(width, dependent.name.count), withPad: " ", startingAt: 0)
                let how = dependent.how.joined(separator: ", ") + (dependent.certain ? "" : ", by name only")
                lines.append("  \(name)  \(dependent.location)  \(how)")
            }
            if result.direct.count > Self.directLimit {
                lines.append("  … and \(result.direct.count - Self.directLimit) more. `--json` lists them all.")
            }
        }

        for (index, level) in result.indirect.enumerated() {
            lines.append("")
            lines.append("THROUGH THOSE (level \(index + 2), \(level.count))")
            let shown = level.prefix(Self.indirectLimit).joined(separator: ", ")
            let hidden = level.count - min(level.count, Self.indirectLimit)
            lines.append("  " + shown + (hidden > 0 ? ", and \(hidden) more" : ""))
        }

        for reach in result.viaProtocols {
            lines.append("")
            lines.append("THROUGH \(reach.protocol) (\(Prose.count(reach.dependents.count, "type")) \(reach.dependents.count == 1 ? "holds" : "hold") the protocol, and reach this type wherever it is the conformance passed in)")
            let shown = reach.dependents.prefix(Self.indirectLimit).joined(separator: ", ")
            let hidden = reach.dependents.count - min(reach.dependents.count, Self.indirectLimit)
            lines.append("  " + shown + (hidden > 0 ? ", and \(hidden) more" : ""))
        }

        lines.append("")
        if result.tests.isEmpty {
            lines.append(result.hasTests
                ? "TESTS\n  No test file names anything this reaches."
                : "TESTS\n  Keel found no test files in this project.")
        } else {
            let near = result.tests.filter { !$0.distant }
            let distant = result.tests.count - near.count
            // Files naming the target are the ones to run first, so where there
            // are any, those reaching it only through a user are counted.
            let direct = near.filter(\.direct)
            let shown = direct.isEmpty ? near : direct
            let indirect = near.count - shown.count
            if near.isEmpty {
                lines.append("TESTS\n  No test file names this or what uses it directly.")
            } else {
                lines.append("TESTS TO RUN (\(Prose.count(shown.count, "file")))")
            }
            for test in shown.prefix(Self.testLimit) {
                let names = test.mentions.prefix(4).joined(separator: ", ") + (test.mentions.count > 4 ? ", …" : "")
                lines.append("  \(test.location)  \(test.direct ? "names" : "through") \(names)")
            }
            if shown.count > Self.testLimit {
                lines.append("  … and \(shown.count - Self.testLimit) more. `--json` lists them all.")
            }
            if indirect > 0 {
                lines.append("  \(Prose.count(indirect, "more file")) \(indirect == 1 ? "names" : "name") "
                    + "only something that uses it. `--json` lists them all.")
            }
            if distant > 0 {
                lines.append("  \(Prose.count(distant, "more file")) \(distant == 1 ? "names" : "name") "
                    + "something further out. `--json` lists them all.")
            }
        }

        lines.append("")
        if result.unmatched.isEmpty {
            lines.append("Keel matched the name in every file that writes it in code.")
        } else {
            lines.append("NOT MATCHED (these write the name; check them by hand)")
            for location in result.unmatched.prefix(UnmatchedMentions.shownLimit) {
                lines.append("  " + location)
            }
            let hidden = result.unmatched.count - min(result.unmatched.count, UnmatchedMentions.shownLimit)
            if hidden > 0 { lines.append("  … and \(hidden) more. `--json` lists them all.") }
        }

        if !result.findings.isEmpty {
            lines.append("")
            lines.append("ALREADY FLAGGED HERE (keel check)")
            for finding in result.findings {
                let place = finding.location.map { "\($0)  " } ?? ""
                lines.append("  \(finding.severity.displayName)  \(place)\(finding.message)  [\(finding.rule)]")
            }
        }

        lines.append("")
        lines.append("References are mentions in source, not calls seen at runtime. A test listed names a "
            + "type above; whether it exercises your change, Keel cannot tell.")
        return lines.joined(separator: "\n") + "\n"
    }
}
