import ArgumentParser
import Foundation
import KeelKit

struct Inspect: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "inspect",
        abstract: "Report the structure of an existing iOS project.",
        discussion: """
            Reads the project's own files — no xcodebuild, no network, no AI. \
            That means it also works on a project that does not currently \
            compile, which is often when you most need to understand it.
            """
    )

    @Argument(help: "Project directory. Defaults to the working directory.")
    var path: String?

    @OptionGroup var platformOption: PlatformOption

    @Flag(name: .customLong("json"), help: "Emit JSON instead of a report.")
    var json = false

    @Flag(name: .customLong("dependencies"), help: "Report what each part of the project imports.")
    var dependencies = false

    @Flag(name: .customLong("relationships"), help: "Report how the project's own types refer to each other.")
    var relationships = false

    @Flag(name: .customLong("graph"), help: "Report what depends on what, at every scope.")
    var graph = false

    func run() throws {
        let console = Console.shared
        let root = URL(fileURLWithPath: path ?? FileManager.default.currentDirectoryPath)

        let inspection: ProjectModel
        do {
            inspection = try ProjectScanner(root: root, platform: try platformOption.resolved()).scan()
        } catch let error as ProjectScanner.ScanError {
            console.error(error.description)
            throw ExitCode.failure
        }

        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            // `--graph` narrows what is emitted, because the dependency graph
            // is derived from the model rather than part of it.
            let encoded = graph
                ? try encoder.encode(inspection.dependencyGraph())
                : try encoder.encode(inspection)
            print(String(decoding: encoded, as: UTF8.self))
            return
        }

        if dependencies {
            renderDependencies(inspection, console: console)
            return
        }

        if relationships {
            renderRelationships(inspection, console: console)
            return
        }

        if graph {
            renderGraph(inspection, console: console)
            return
        }

        render(inspection, console: console)
    }

    // MARK: - Dependencies

    /// What each feature and module reaches for.
    ///
    /// The limitation is printed rather than left to be discovered: imports
    /// only cross module boundaries, so in a single-target app one feature
    /// using another's types produces no import and appears here as nothing at
    /// all. Silence in this report means "no import", never "no coupling".
    private func renderDependencies(_ inspection: ProjectModel, console: Console) {
        let graph = inspection.importGraph
        console.heading(inspection.name)

        let dependencies = graph.dependencies()
        guard !dependencies.isEmpty else {
            console.detail("Nothing imports anything Keel could place.")
            return
        }

        for dependency in dependencies {
            console.heading(dependency.owner)
            let width = dependency.imports.map(\.module.count).max() ?? 0
            for imported in dependency.imports {
                let name = imported.module.padding(
                    toLength: max(width, 1), withPad: " ", startingAt: 0
                )
                let files = imported.evidence.count
                console.detail(
                    "→ \(name)  \(imported.kind.displayName)"
                    + "  \(files) file\(files == 1 ? "" : "s")"
                )
            }
        }

        renderCycles(graph, console: console)

        if graph.isSingleModule {
            console.heading("Scope")
            console.detail("Every target here compiles as one module, so features cannot")
            console.detail("import each other. Absence of a line below a feature means no")
            console.detail("import — not that nothing depends on it.")
        }
    }

    private func renderCycles(_ graph: ImportGraph, console: Console) {
        let cycles = graph.cycles()
        guard !cycles.isEmpty else { return }

        console.heading("Import cycles (\(cycles.count))")
        for cycle in cycles {
            console.detail(cycle.joined(separator: " → "))
        }
        // Reported, not judged: this phase establishes that a cycle exists.
        console.detail("")
        console.detail("Reported, not failed. A cycle between modules is usually a")
        console.detail("problem and occasionally deliberate.")
    }

    // MARK: - Relationships

    /// How the project's own types are made of each other.
    ///
    /// The report is arranged by layer rather than by file, because the
    /// question this answers is architectural: not "what is in this folder"
    /// but "what does the presentation layer actually depend on".
    ///
    /// Two limits are printed rather than left to be inferred. These are
    /// mentions found in source, not calls observed at runtime — Keel can say
    /// a line names a type and can point at the line, and says nothing about
    /// whether it runs. And the graph is built from production code only, so a
    /// type used solely by tests appears here as unreferenced.
    private func renderRelationships(_ inspection: ProjectModel, console: Console) {
        let graph = inspection.typeGraph
        console.heading(inspection.name)

        guard !graph.nodes.isEmpty else {
            console.detail("No Swift types found to relate.")
            return
        }

        console.detail(
            "\(graph.nodes.count) type\(graph.nodes.count == 1 ? "" : "s"), "
            + "\(graph.references.count) reference\(graph.references.count == 1 ? "" : "s") "
            + "between them."
        )
        console.detail("Read from the app's own source; test targets are left out.")

        renderRoles(graph, console: console)

        for layer in TypeRole.Layer.allCases {
            renderLayer(layer, of: graph, console: console)
        }

        renderRelationshipFindings(graph, console: console)

        console.heading("Scope")
        console.detail("These are references written in source: one type names another, at")
        console.detail("a line you can open. Not a call graph — Keel does not claim any of")
        console.detail("them runs, or in what order.")
    }

    private func renderRoles(_ graph: TypeGraph, console: Console) {
        let counts = graph.roleCounts()
        guard !counts.isEmpty else { return }

        console.heading("Roles")
        let width = counts.map(\.role.displayName.count).max() ?? 0
        for entry in counts {
            let name = entry.role.displayName.padding(
                toLength: max(width, 1), withPad: " ", startingAt: 0
            )
            console.detail("\(name)  \(entry.count)")
        }
    }

    private func renderLayer(_ layer: TypeRole.Layer, of graph: TypeGraph, console: Console) {
        let relationships = graph.relationships(inLayer: layer)
        guard !relationships.isEmpty else { return }

        console.heading("\(layer.displayName) relationships (\(relationships.count))")

        var lastSubject: String?
        for relationship in relationships {
            if relationship.from != lastSubject {
                console.detail(relationship.from)
                lastSubject = relationship.from
            }
            let evidence = relationship.evidence.count
            console.detail(
                "  → \(relationship.to)  \(relationship.principalKind.displayName)"
                + (evidence > 1 ? "  \(evidence) mentions" : "")
            )
        }
    }

    /// Relationships that usually mean something is wrong.
    ///
    /// Named and not failed. Each of these is occasionally deliberate, and
    /// Keel is not in a position to tell which — so it says what it found,
    /// says how firmly, and leaves the call to whoever knows the codebase.
    private func renderRelationshipFindings(_ graph: TypeGraph, console: Console) {
        let findings = graph.findings
        guard !findings.isEmpty else { return }

        console.heading("Worth a look (\(findings.count))")
        for finding in findings {
            console.detail("\(finding.headline)  \(finding.support.displayName)")
            console.detail("  \(finding.rule.summary)")
            for reference in finding.evidence.prefix(3) {
                console.detail("  \(reference.location)  \(reference.kind.displayName)")
            }
            if finding.evidence.count > 3 {
                console.detail("  and \(finding.evidence.count - 3) more")
            }
        }
        console.detail("")
        console.detail("Reported, not failed. Each of these is sometimes on purpose.")
    }

    // MARK: - Dependency graph

    /// What depends on what, at every scope the project has one.
    ///
    /// Imports and type references answered together. Held apart they each
    /// have a blind spot — an import cannot cross into a single module, a type
    /// reference cannot see a package — and the blind spots do not overlap.
    private func renderGraph(_ inspection: ProjectModel, console: Console) {
        let graph = inspection.dependencyGraph()
        console.heading(inspection.name)

        guard !graph.links.isEmpty else {
            console.detail("Nothing depends on anything Keel could place.")
            return
        }

        console.detail(
            "\(graph.links.count) dependenc\(graph.links.count == 1 ? "y" : "ies") found, "
            + "from imports and type references together."
        )

        var drawn = false
        for scope in DependencyScope.structural {
            drawn = renderTree(scope, of: graph, console: console) || drawn
        }

        if !drawn {
            console.heading("Scope")
            console.detail("Nothing in this project groups into targets, modules, features or")
            console.detail("layers that depend on each other. Try --relationships for the")
            console.detail("type-level view.")
        }

        renderExternal(graph, console: console)
        renderGraphCycles(graph, console: console)
        renderViolations(graph, console: console)
    }

    /// One scope's tree, with the evidence behind each branch.
    ///
    /// Returns whether it drew anything, so the report can say plainly when a
    /// project has no structure to draw rather than printing nothing at all.
    @discardableResult
    private func renderTree(
        _ scope: DependencyScope,
        of graph: DependencyGraph,
        console: Console
    ) -> Bool {
        let branches = graph.tree(at: scope)
        guard !branches.isEmpty else { return false }

        console.heading("\(scope.displayName) dependencies")

        for branch in branches {
            console.detail(branch.name)
            let width = branch.dependencies.map(\.to.count).max() ?? 0

            for (index, edge) in branch.dependencies.enumerated() {
                let isLast = index == branch.dependencies.count - 1
                let name = edge.to.padding(toLength: max(width, 1), withPad: " ", startingAt: 0)
                let count = edge.evidence.count
                console.detail(
                    "  \(isLast ? "└──" : "├──") \(name)  "
                    + "\(count) \(count == 1 ? "link" : "links")"
                    + "  \(edge.evidence[0].location)"
                )
            }
        }
        return true
    }

    /// What the project reaches for outside itself.
    ///
    /// Kept separate from the trees above: a framework is a dependency, but it
    /// is not part of the architecture being described, and mixing the two
    /// makes both harder to read.
    private func renderExternal(_ graph: DependencyGraph, console: Console) {
        let scope: DependencyScope = graph.tree(at: .feature).isEmpty ? .module : .feature
        let external = graph
            .edges(at: scope, includingExternal: true)
            .filter { $0.evidence.contains { $0.to.isExternal } }
        guard !external.isEmpty else { return }

        console.heading("Outside the project, by \(scope.displayName.lowercased())")
        var lastFrom: String?
        for edge in external {
            if edge.from != lastFrom {
                console.detail(edge.from)
                lastFrom = edge.from
            }
            console.detail("  → \(edge.to)  \(edge.evidence.count) import\(edge.evidence.count == 1 ? "" : "s")")
        }
    }

    private func renderGraphCycles(_ graph: DependencyGraph, console: Console) {
        let found = DependencyScope.structural
            .map { (scope: $0, cycles: graph.cycles(at: $0)) }
            .filter { !$0.cycles.isEmpty }
        guard !found.isEmpty else { return }

        console.heading("Cycles")
        for entry in found {
            for cycle in entry.cycles {
                console.detail("\(entry.scope.displayName.lowercased())  \(cycle.joined(separator: " → "))")
            }
        }
        console.detail("")
        console.detail("Reported, not failed. A cycle is usually a problem and occasionally")
        console.detail("deliberate — and unlike a direction, it needs no rule to be wrong.")
    }

    /// Dependencies running against a direction the project itself establishes.
    private func renderViolations(_ graph: DependencyGraph, console: Console) {
        let violations = graph.violations
        guard !violations.isEmpty else { return }

        console.heading("Against the grain (\(violations.count))")
        for violation in violations {
            console.detail(violation.headline)
            console.detail("  \(violation.rule.summary).")
            for link in violation.evidence.prefix(3) {
                console.detail("  \(link.location)  \(link.describedInFull)")
            }
            if violation.evidence.count > 3 {
                console.detail("  and \(violation.evidence.count - 3) more")
            }
        }
        console.detail("")
        console.detail("Only where the project establishes a direction — shared code exists")
        console.detail("to be used by features. One feature using another is an edge above,")
        console.detail("not a fault: nothing here says which way that one should run.")
    }

    // MARK: - Report

    private func render(_ inspection: ProjectModel, console: Console) {
        console.heading(inspection.name)

        if let unread = inspection.unread {
            console.warn(unread)
        }
        if let workspace = inspection.workspacePath {
            console.detail("Workspace         \(workspace)")
        }
        if !inspection.platforms.isEmpty {
            console.detail("Platform          \(inspection.platforms.joined(separator: ", "))")
        }
        if let deployment = inspection.minimumDeploymentTarget {
            console.detail("Minimum OS        \(deployment)")
        }
        if let swift = inspection.swiftVersion {
            console.detail("Swift             \(swift)")
        }
        if let bundleID = inspection.appTargets.compactMap(\.bundleIdentifier).first {
            console.detail("Bundle identifier \(bundleID)")
        }

        renderTargets(inspection, console: console)
        renderModules(inspection, console: console)
        renderFeatures(inspection, console: console)
        renderSchemes(inspection, console: console)
        renderPackages(inspection, console: console)
        renderSource(inspection, console: console)
        renderDeclarations(inspection, console: console)
        renderArchitecture(inspection, console: console)
    }

    /// What the facts above add up to.
    ///
    /// Reported last and with its evidence attached, so a reader who disagrees
    /// with a conclusion can see exactly which counts produced it. The right
    /// column says whether a finding came from the code or from what someone
    /// named a folder — a distinction worth more than the verdict itself.
    private func renderArchitecture(_ inspection: ProjectModel, console: Console) {
        let architecture = inspection.architecture
        let findings = architecture.findings

        console.heading("Architecture")
        console.paragraph(architecture.summary)
        for line in architecture.flowSummary {
            console.paragraph(line)
        }
        // Worth saying, because these counts are deliberately smaller than the
        // ones above: a test double imitates production code on purpose.
        console.paragraph("Counted from the app's own source; test targets are left out.")
        console.write()

        let labelWidth = findings.map(\.dimension.count).max() ?? 0
        let valueWidth = findings.map(\.value.count).max() ?? 0
        let indent = String(repeating: " ", count: labelWidth + 2)

        for finding in findings {
            let label = finding.dimension.padding(toLength: labelWidth, withPad: " ", startingAt: 0)
            // An undetermined finding already says so in its value; repeating
            // it in the basis column would be noise.
            let basis = finding.support == .undetermined ? "" : "  \(finding.sourceSummary)"
            let value = finding.value.padding(
                toLength: basis.isEmpty ? finding.value.count : valueWidth,
                withPad: " ",
                startingAt: 0
            )
            console.detail("\(label)  \(value)\(basis)")

            for item in finding.evidence {
                // Wrapped at the column the evidence starts on, so a long
                // statement reads as one block under its finding rather than
                // running off the terminal.
                console.paragraph(item.statement, indent: labelWidth + 2)
                // Locations only for the relationship evidence. A declaration
                // count is checkable by re-reading the project; "this view
                // holds that repository" is only checkable if it says where.
                if item.basis == .structuralRelationship, !item.locations.isEmpty {
                    // One per line. Several paths joined onto one line were
                    // the longest thing Keel printed, and a path is the thing
                    // a reader most wants to select and copy.
                    for location in item.locations {
                        console.detail("\(indent)  \(location)")
                    }
                }
            }
        }
    }

    private func renderTargets(_ inspection: ProjectModel, console: Console) {
        let targets = inspection.allTargets
        guard !targets.isEmpty else { return }

        console.heading("Targets (\(targets.count))")
        let width = targets.map(\.name.count).max() ?? 0
        for target in targets {
            let name = target.name.padding(toLength: max(width, 1), withPad: " ", startingAt: 0)
            console.detail("\(name)  \(target.productType.displayName)")
        }
    }

    private func renderModules(_ inspection: ProjectModel, console: Console) {
        guard !inspection.modules.isEmpty else { return }

        console.heading("Modules (\(inspection.modules.count))")
        let width = inspection.modules.map(\.name.count).max() ?? 0
        for module in inspection.modules {
            let name = module.name.padding(toLength: max(width, 1), withPad: " ", startingAt: 0)
            let files = module.swiftFileCount == 1 ? "1 file" : "\(module.swiftFileCount) files"
            console.detail("\(name)  \(files)")
        }
    }

    private func renderFeatures(_ inspection: ProjectModel, console: Console) {
        guard !inspection.features.isEmpty else { return }

        console.heading("Features (\(inspection.features.count))")
        let counts = inspection.features.map {
            $0.swiftFileCount == 1 ? "1 file" : "\($0.swiftFileCount) files"
        }
        let nameWidth = max(inspection.features.map(\.name.count).max() ?? 0, 1)
        // The count column is padded too. Left to itself, one feature with a
        // two-digit count pushed its own layer column a space right of every
        // other row's.
        let countWidth = max(counts.map(\.count).max() ?? 0, 1)

        for (index, feature) in inspection.features.enumerated() {
            let name = feature.name.padding(toLength: nameWidth, withPad: " ", startingAt: 0)
            guard !feature.layers.isEmpty else {
                // Nothing follows, so padding the count would only leave
                // trailing whitespace on the line.
                console.detail("\(name)  \(counts[index])")
                continue
            }
            let files = counts[index].padding(toLength: countWidth, withPad: " ", startingAt: 0)
            console.detail("\(name)  \(files)  \(feature.layers.joined(separator: ", "))")
        }
    }

    private func renderSchemes(_ inspection: ProjectModel, console: Console) {
        guard !inspection.schemes.isEmpty else { return }

        console.heading("Schemes (\(inspection.schemes.count))")
        for scheme in inspection.schemes {
            console.detail("\(scheme.name)\(scheme.isShared ? "" : "  (not shared)")")
        }

        // A scheme that is not shared lives under xcuserdata, which is
        // gitignored — CI cannot see it, and neither can a colleague.
        let unshared = inspection.schemes.filter { !$0.isShared }
        if !unshared.isEmpty {
            console.warn(
                "\(unshared.count) scheme\(unshared.count == 1 ? " is" : "s are") not shared, "
                + "so a fresh clone and CI cannot build \(unshared.count == 1 ? "it" : "them")."
            )
        }
    }

    private func renderPackages(_ inspection: ProjectModel, console: Console) {
        guard !inspection.dependencies.isEmpty else { return }

        console.heading("Package dependencies (\(inspection.dependencies.count))")
        let width = inspection.dependencies.map(\.name.count).max() ?? 0
        for package in inspection.dependencies {
            let name = package.name.padding(toLength: max(width, 1), withPad: " ", startingAt: 0)
            console.detail("\(name)  \(package.requirement ?? "")")
        }
    }

    private func renderDeclarations(_ inspection: ProjectModel, console: Console) {
        let analysis = inspection.analysis
        guard !analysis.types.isEmpty else { return }

        console.heading("Declarations")

        // Counted by kind, so the shape of the codebase is visible at a glance.
        for entry in analysis.declarationCounts() {
            let label = entry.kind.pluralName.capitalized
            console.detail("\(label.padding(toLength: 18, withPad: " ", startingAt: 0))\(entry.count)")
        }

        console.detail("\("Functions".padding(toLength: 18, withPad: " ", startingAt: 0))\(analysis.functionCount)")
        if analysis.asyncFunctionCount > 0 {
            console.detail("\("  async".padding(toLength: 18, withPad: " ", startingAt: 0))\(analysis.asyncFunctionCount)")
        }
        if analysis.throwingFunctionCount > 0 {
            console.detail("\("  throwing".padding(toLength: 18, withPad: " ", startingAt: 0))\(analysis.throwingFunctionCount)")
        }

        renderPatterns(analysis, console: console)
        renderImports(analysis, console: console)
    }

    /// Counts of the patterns that say how a codebase is built.
    ///
    /// The list itself lives on `SourceAnalysis`, so `inspect` and `document`
    /// cannot end up describing the same project differently.
    private func renderPatterns(_ analysis: SourceAnalysis, console: Console) {
        let patterns = analysis.notablePatterns()
        guard !patterns.isEmpty else { return }

        console.heading("Patterns")
        let width = patterns.map(\.name.count).max() ?? 0
        for pattern in patterns {
            let name = pattern.name.padding(toLength: max(width, 1), withPad: " ", startingAt: 0)
            console.detail("\(name)  \(pattern.count)")
        }
    }

    /// The most-imported modules, which is the clearest signal of what a
    /// codebase is actually built on.
    private func renderImports(_ analysis: SourceAnalysis, console: Console) {
        let counts = analysis.importCounts().prefix(8)
        guard !counts.isEmpty else { return }

        console.heading("Most imported")
        let width = counts.map(\.module.count).max() ?? 0
        for entry in counts {
            let name = entry.module.padding(toLength: max(width, 1), withPad: " ", startingAt: 0)
            console.detail("\(name)  \(entry.files) file\(entry.files == 1 ? "" : "s")")
        }
    }

    private func renderSource(_ inspection: ProjectModel, console: Console) {
        let source = inspection.source
        guard source.swiftFileCount > 0 else { return }

        console.heading("Source")
        console.detail("Swift files       \(source.swiftFileCount)")
        console.detail("Lines             \(source.lineCount)")
        console.detail("UI                \(source.uiFramework)")

        var observation: [String] = []
        if source.usesObservationMacro { observation.append("@Observable") }
        if source.usesObservableObject { observation.append("ObservableObject") }
        if source.usesCombine { observation.append("Combine") }
        if !observation.isEmpty {
            console.detail("Observation       \(observation.joined(separator: ", "))")
        }

        if source.usesAsyncAwait {
            console.detail("Concurrency       async/await")
        }
        if let strict = inspection.allTargets.compactMap(\.strictConcurrency).first {
            console.detail("Strict concurrency \(strict)")
        }

        var persistence: [String] = []
        if source.usesSwiftData { persistence.append("SwiftData") }
        if source.usesCoreData { persistence.append("Core Data") }
        if !persistence.isEmpty {
            console.detail("Persistence       \(persistence.joined(separator: ", "))")
        }

        var testing: [String] = []
        if source.usesSwiftTesting { testing.append("Swift Testing") }
        if source.usesXCTest { testing.append("XCTest") }
        if !inspection.testTargets.isEmpty {
            testing.append("\(inspection.testTargets.count) test target\(inspection.testTargets.count == 1 ? "" : "s")")
        }
        console.detail("Testing           \(testing.isEmpty ? "none detected" : testing.joined(separator: ", "))")

        if !inspection.configurations.isEmpty {
            let names = Array(Set(inspection.configurations.map(\.name))).sorted()
            console.detail("Configurations    \(names.joined(separator: ", "))")
        }

        if inspection.testTargets.isEmpty {
            console.warn("No test target found.")
        }
    }
}
