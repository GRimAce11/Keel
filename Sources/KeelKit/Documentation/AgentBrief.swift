import Foundation

/// A one-screen account of a project, for a coding agent to read once at the
/// start of a session instead of opening files to find out what it is made of.
///
/// It says nothing `PROJECT.md` does not, and is cut to fit a context window:
/// plain text rather than Markdown tables, one line per finding, names rather
/// than evidence, and the `keel check` findings counted by rule with only the
/// first few spelled out. The evidence is one command away, and the brief says
/// which command.
///
/// The rules and prohibitions come from `ProjectContext`, and the concerns from
/// `ProjectChecker`, for the reason `PROJECT.md` takes them from there: an agent
/// that does what the brief says passes `keel check`, because both come from the
/// same place.
public struct AgentBrief {

    public let model: ProjectModel

    /// How many findings to spell out with their file and line. The rest are
    /// counted by rule. Errors are always spelled out, whatever the limit,
    /// because an error is a fact about the project an agent must not miss.
    public let concernLimit: Int

    private let baseline: CheckBaseline?

    /// The most feature names listed by name before the rest are counted.
    static let featureLimit = 60

    public init(model: ProjectModel, baseline: CheckBaseline? = nil, concernLimit: Int = 10) {
        self.model = model
        self.baseline = baseline
        self.concernLimit = max(0, concernLimit)
    }

    public func text() -> String {
        let context = ProjectContext(model: model)
        let sections: [String?] = [
            header(),
            architecture(),
            layout(),
            list("Start here", context.importantFiles().map { "\($0.path)  \($0.purpose)" }),
            list("Rules this project follows", context.architectureRules()),
            list("Conventions", context.conventions()),
            list("Do not", context.prohibitions()),
            stack(context),
            concerns(context),
            more(),
        ]
        return sections.compactMap { $0 }.joined(separator: "\n\n") + "\n"
    }

    // MARK: - Header

    private func header() -> String {
        var facts = [model.name]
        if !model.platforms.isEmpty { facts.append(model.platforms.joined(separator: ", ")) }
        if let deployment = model.minimumDeploymentTarget {
            facts.append(model.platform == .android ? "min SDK \(deployment)" : "minimum OS \(deployment)")
        }
        if let swift = model.swiftVersion { facts.append("Swift \(swift)") }
        if model.source.swiftFileCount > 0 {
            facts.append(
                "\(Prose.count(model.source.swiftFileCount, model.platform.sourceFileNoun)), "
                + Prose.count(model.source.lineCount, "line")
            )
        }

        var lines = [facts.joined(separator: " · "), model.architecture.summary]
        if let other = model.alsoFound {
            lines.append("This folder also holds an \(other.displayName) project, not read here. "
                         + "Pass --platform \(other.rawValue) (or `platform` to the MCP tools) to read it.")
        }
        if let unread = model.unread { lines.append(unread) }
        return (lines + [
            "From Keel \(KeelVersion.current) static analysis of the project's files: no build, no network, no AI. "
                + "Basis: \"code\" is declared in source, \"relationships\" is types holding or constructing "
                + "each other, \"naming\" rests only on what something is called. Absent means undetermined, not false.",
        ]).joined(separator: "\n")
    }

    // MARK: - Architecture

    private func architecture() -> String? {
        let findings = model.architecture.findings
        guard !findings.isEmpty else { return nil }

        let labelWidth = findings.map(\.dimension.count).max() ?? 0
        let valueWidth = findings.map(\.value.count).max() ?? 0
        let rows = findings.flatMap { finding -> [String] in
            let label = finding.dimension.padding(toLength: labelWidth, withPad: " ", startingAt: 0)
            guard finding.support != .undetermined else { return ["  \(label)  \(finding.value)"] }
            let value = finding.value.padding(toLength: valueWidth, withPad: " ", startingAt: 0)
            return ["  \(label)  \(value)  \(finding.sourceSummary)"]
                + finding.grounds.map { "      \($0)" }
        }
        return (["ARCHITECTURE"] + rows).joined(separator: "\n")
    }

    // MARK: - Layout

    private func layout() -> String? {
        var lines: [String] = []

        if !model.modules.isEmpty {
            let modules = model.modules.map { "\($0.name) (\($0.swiftFileCount))" }
            lines.append("  Modules: " + modules.joined(separator: ", "))
        }

        if !model.features.isEmpty {
            let shown = model.features.prefix(Self.featureLimit).map { "\($0.name) \($0.swiftFileCount)" }
            var named = shown.joined(separator: ", ")
            let hidden = model.features.count - shown.count
            if hidden > 0 { named += ", and \(hidden) more" }
            lines.append("  Features (\(model.features.count), \(model.platform.sourceFileNoun)s each): \(named)")

            if let layering = typicalLayering() {
                lines.append("  Most features are split into \(layering).")
            }
        }

        guard !lines.isEmpty else { return nil }
        return (["LAYOUT"] + lines).joined(separator: "\n")
    }

    /// The layer split most features share, so the agent knows where a new file
    /// goes without listing every feature's folders. Only stated when it is
    /// actually the majority; a split one feature in three uses is not a pattern.
    private func typicalLayering() -> String? {
        let layered = model.features.filter { !$0.layers.isEmpty }
        guard !layered.isEmpty else { return nil }

        var counts: [[String]: Int] = [:]
        for feature in layered { counts[feature.layers, default: 0] += 1 }
        guard let (layers, count) = counts.max(by: { left, right in
            left.value != right.value ? left.value < right.value : left.key.joined() > right.key.joined()
        }), count * 2 > model.features.count else { return nil }

        return "\(Prose.list(layers)) (\(count) of \(model.features.count))"
    }

    // MARK: - Stack

    private func stack(_ context: ProjectContext) -> String? {
        var lines = model.platform == .android && model.dependencies.count > 12
            ? ["  Libraries (\(model.dependencies.count)), by group: " + Self.groups(of: model.dependencies.map(\.name)) + "."]
            : context.dependencyRules().map { "  \($0)" }

        let tests = model.testTargets.map(\.name)
        if !tests.isEmpty {
            var frameworks: [String] = []
            if model.source.usesSwiftTesting { frameworks.append(model.platform == .android ? "JUnit 5" : "Swift Testing") }
            if model.source.usesXCTest { frameworks.append(model.platform == .android ? "JUnit 4" : "XCTest") }
            let using = frameworks.isEmpty ? "" : ", using \(Prose.list(frameworks))"
            lines.append("  Test targets: \(Prose.list(tests))\(using).")
        }

        if let scheme = model.schemes.first(where: \.isShared)?.name ?? model.schemes.first?.name {
            lines.append("  Scheme: \(scheme).")
        }

        guard !lines.isEmpty else { return nil }
        return (["STACK"] + lines).joined(separator: "\n")
    }

    /// `androidx.compose (11), com.squareup.retrofit2 …`: Gradle coordinates
    /// by group, so fifty libraries read as a stack rather than a list.
    /// AndroidX is split one level further, since `androidx` alone says nothing.
    static func groups(of coordinates: [String]) -> String {
        var counts: [String: Int] = [:]
        for coordinate in coordinates {
            let group = coordinate.split(separator: ":").first.map(String.init) ?? coordinate
            let parts = group.split(separator: ".")
            let key = parts.first == "androidx" && parts.count > 1 ? "androidx.\(parts[1])" : group
            counts[key, default: 0] += 1
        }
        return counts.sorted { $0.key < $1.key }
            .map { $0.value > 1 ? "\($0.key) (\($0.value))" : $0.key }
            .joined(separator: ", ")
    }

    // MARK: - Concerns

    private func concerns(_ context: ProjectContext) -> String {
        let everything = context.concerns()
        let outcome = baseline?.apply(to: everything)
        let findings = (outcome?.remaining ?? everything).ordered()

        let errors = findings.errors
        let warnings = findings.warnings
        var heading = "CONCERNS (keel check): \(Prose.count(errors.count, "error")), "
            + Prose.count(warnings.count, "warning")
        if let outcome, outcome.accepted > 0 {
            heading += ", \(outcome.accepted) more accepted by the baseline"
        }
        guard !findings.isEmpty else { return heading + ". Nothing to fix." }

        var lines = [heading]
        lines.append("  Errors are structural facts. Warnings rest on naming or on what syntax cannot see.")

        var byRule: [String: Int] = [:]
        for finding in findings { byRule[finding.rule, default: 0] += 1 }
        let rules = byRule.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        lines.append("  By rule: " + rules.map { "\($0.key) \($0.value)" }.joined(separator: ", "))

        let spelled = errors + Self.sample(warnings, limit: concernLimit, ruleOrder: rules.map(\.key))
        for finding in spelled {
            let severity = finding.severity == .error ? "error" : "warning"
            let place = finding.location.map { "\($0)  " } ?? ""
            lines.append("  \(severity)  \(place)\(finding.message)  [\(finding.rule)]")
        }

        let unlisted = findings.count - spelled.count
        if unlisted > 0 {
            lines.append("  … and \(unlisted) more. `keel check` lists them all.")
        }
        return lines.joined(separator: "\n")
    }

    /// Up to `limit` warnings, one from each rule in turn, most frequent rule
    /// first. Taken in plain order, ten warnings on a real app were ten of one
    /// kind of cycle, and the agent learned nothing about the other rules.
    static func sample(_ warnings: [Diagnostic], limit: Int, ruleOrder: [String]) -> [Diagnostic] {
        var queues = Dictionary(grouping: warnings, by: \.rule)
        var picked: [Diagnostic] = []
        while picked.count < limit, queues.values.contains(where: { !$0.isEmpty }) {
            for rule in ruleOrder where picked.count < limit {
                guard var queue = queues[rule], !queue.isEmpty else { continue }
                picked.append(queue.removeFirst())
                queues[rule] = queue
            }
        }
        return picked
    }

    // MARK: - More

    private func more() -> String {
        [
            "MORE",
            "  keel where <Type>...           where a type is declared, and what uses it",
            "  keel impact <Type|file>        what a change there can reach",
            "  keel check --explain           every finding, with why it exists",
            "  keel inspect --graph           what depends on what, at every scope",
            "  keel inspect --relationships   how the project's types refer to each other",
            "  keel diff origin/main..HEAD    what a branch changed architecturally",
        ].joined(separator: "\n")
    }

    // MARK: - Helpers

    private func list(_ title: String, _ items: [String]) -> String? {
        guard !items.isEmpty else { return nil }
        return ([title.uppercased()] + items.map { "  - \($0)" }).joined(separator: "\n")
    }
}
