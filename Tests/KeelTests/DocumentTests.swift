import Foundation
import Testing
@testable import KeelKit

/// `document` is tested against projects Keel itself generates, for the same
/// reason inspection is: a real project that builds cannot drift from the
/// format Xcode actually writes.
@Suite("ProjectDocument")
struct ProjectDocumentTests {

    private let console = Console(useColor: false)

    private func document(
        components: Set<Component> = Set(Component.allCases)
    ) throws -> (markdown: String, model: ProjectModel) {
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-document-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destination) }

        let configuration = ProjectConfiguration(
            name: try ProjectName("Probe"),
            bundleIdentifierPrefix: "com.acme",
            components: components
        )
        let outcome = try ProjectGenerator(configuration: configuration, console: console)
            .generate(in: destination, initializeGit: false)
        let model = try ProjectScanner(root: outcome.projectDirectory).scan()
        return (ProjectDocument(model: model).markdown(), model)
    }

    // MARK: - Identity

    @Test("The document marks itself as Keel's, so a rerun can replace it")
    func marksItsOwnOutput() throws {
        let (markdown, _) = try document()

        #expect(markdown.contains(ProjectDocument.marker))
        #expect(ProjectDocument.isGenerated(markdown))
        // A file someone wrote by hand must not be mistaken for Keel's.
        #expect(!ProjectDocument.isGenerated("# My project\n\nNotes I wrote."))
    }

    @Test("Rendering the same project twice produces the same bytes")
    func isDeterministic() throws {
        // No timestamp, by design: a document that changes on every run buries
        // the change that mattered, and re-running must produce an empty diff.
        let (first, model) = try document()
        let second = ProjectDocument(model: model).markdown()

        #expect(first == second)
        #expect(!first.contains("Generated on"))
    }

    // MARK: - Content

    @Test("The document opens with the architecture summary")
    func leadsWithTheSummary() throws {
        let (markdown, model) = try document()

        #expect(markdown.hasPrefix("# Probe\n"))
        #expect(markdown.contains(model.architecture.summary))
    }

    @Test("Every architecture finding reaches the document with its evidence")
    func carriesEveryFinding() throws {
        let (markdown, model) = try document()

        for finding in model.architecture.findings {
            #expect(markdown.contains(finding.dimension), "missing \(finding.dimension)")
            for item in finding.evidence {
                #expect(markdown.contains(item.statement), "missing evidence: \(item.statement)")
            }
        }
    }

    @Test("Structure, targets and schemes come from the model")
    func reportsStructure() throws {
        let (markdown, model) = try document()

        #expect(markdown.contains("| Articles |"))
        #expect(markdown.contains("Data, Domain, Presentation"))
        for target in model.allTargets {
            #expect(markdown.contains("| \(target.name) |"), "missing target \(target.name)")
        }
        #expect(markdown.contains("Test targets: ProbeTests"))
    }

    @Test("An empty dependency list is reported as a fact, not omitted")
    func reportsAbsenceOfDependencies() throws {
        // "No package dependencies" is derived from the project — the list is
        // empty — so it is stated rather than left to inference.
        let (markdown, _) = try document()
        #expect(markdown.contains("No package dependencies."))
    }

    @Test("The document draws the dependency graph the report already carries")
    func drawsHowItFitsTogether() throws {
        let (markdown, model) = try document()
        let graph = model.dependencyGraph()

        #expect(markdown.contains("## How it fits together"))

        // A generated project has one feature, so nothing couples at feature
        // scope and the partition diagram is drawn at module scope instead.
        #expect(graph.edges(at: .feature).isEmpty)
        #expect(markdown.contains("### Module dependencies"))
        #expect(markdown.contains("### Layer dependencies"))

        // Every arrow, and only arrows the graph reports.
        for edge in graph.edges(at: .module) {
            #expect(
                markdown.contains("    \(edge.from) --> \(edge.to)"),
                "module edge missing from the diagram: \(edge.from) -> \(edge.to)"
            )
        }
        for edge in graph.edges(at: .layer) {
            #expect(
                markdown.contains("    \(edge.from) --> \(edge.to)"),
                "layer edge missing from the diagram: \(edge.from) -> \(edge.to)"
            )
        }
    }

    @Test("The diagrams are fenced as mermaid, so GitHub renders them")
    func diagramsAreMermaid() throws {
        let (markdown, _) = try document()

        let fences = markdown.components(separatedBy: "```mermaid").count - 1
        #expect(fences == 2, "expected a partition diagram and a layer diagram")
        #expect(markdown.contains("```mermaid\nflowchart TD"))
    }

    @Test("A scope the project has nothing to say at is left out of the section")
    func omitsTheScopesWithNothingToSay() throws {
        // No components means no feature folders, so nothing is divided into
        // layers. The module diagram still has something to show, and the
        // layer heading must not appear above an empty box.
        let (markdown, model) = try document(components: [])
        let graph = model.dependencyGraph()

        #expect(!graph.edges(at: .module).isEmpty)
        #expect(graph.edges(at: .layer).isEmpty)

        #expect(markdown.contains("## How it fits together"))
        #expect(markdown.contains("### Module dependencies"))
        #expect(!markdown.contains("### Layer dependencies"))

        let fences = markdown.components(separatedBy: "```mermaid").count - 1
        #expect(fences == 1, "expected only the module diagram")
    }

    // MARK: - Restraint

    @Test("A minimal project gets no claim the evidence does not support")
    func inventsNothingForAMinimalProject() throws {
        let (markdown, _) = try document(components: [])

        #expect(markdown.contains("SwiftUI, no view models"))
        #expect(!markdown.contains("MVVM"))
        // Where nothing settles the question the table says so.
        #expect(markdown.contains("| Observation | Undetermined |"))
        // And sections with no data are absent rather than empty.
        #expect(!markdown.contains("### Features"))
    }

    @Test("A project without tests is warned about rather than described as fine")
    func flagsMissingTests() throws {
        let (markdown, _) = try document(components: [])
        #expect(markdown.contains("No test target and no testing framework found."))
    }

    // MARK: - Markdown safety

    @Test("A pipe in a value cannot break the table it sits in")
    func escapesTableCells() {
        let model = ProjectModel(
            name: "Odd",
            rootPath: "/tmp/Odd",
            workspacePath: nil,
            projects: [],
            schemes: [],
            dependencies: [
                PackageDependency(name: "a|b", url: nil, requirement: "1.0|2.0", isLocal: false)
            ],
            configurations: [],
            modules: [],
            features: [],
            source: SourceSummary(
                swiftFileCount: 0, lineCount: 0,
                importsSwiftUI: false, importsUIKit: false,
                usesObservationMacro: false, usesObservableObject: false,
                usesAsyncAwait: false, usesCombine: false,
                usesSwiftData: false, usesCoreData: false,
                usesSwiftTesting: false, usesXCTest: false
            ),
            analysis: SourceAnalysis(files: []),
            importGraph: ImportGraph(edges: [], isSingleModule: true),
            typeGraph: .empty,
            architecture: ArchitectureDetector(
                modules: [], features: [], analysis: SourceAnalysis(files: []),
                typeGraph: .empty, dependencies: .empty
            ).detect()
        )

        let markdown = ProjectDocument(model: model).markdown()
        #expect(markdown.contains("a\\|b"))
        #expect(markdown.contains("1.0\\|2.0"))
    }

    @Test("A project with nothing determinable still produces a valid document")
    func survivesAnEmptyModel() {
        let empty = ProjectModel(
            name: "Empty",
            rootPath: "/tmp/Empty",
            workspacePath: nil,
            projects: [],
            schemes: [],
            dependencies: [],
            configurations: [],
            modules: [],
            features: [],
            source: SourceSummary(
                swiftFileCount: 0, lineCount: 0,
                importsSwiftUI: false, importsUIKit: false,
                usesObservationMacro: false, usesObservableObject: false,
                usesAsyncAwait: false, usesCombine: false,
                usesSwiftData: false, usesCoreData: false,
                usesSwiftTesting: false, usesXCTest: false
            ),
            analysis: SourceAnalysis(files: []),
            importGraph: ImportGraph(edges: [], isSingleModule: true),
            typeGraph: .empty,
            architecture: ArchitectureDetector(
                modules: [], features: [], analysis: SourceAnalysis(files: []),
                typeGraph: .empty, dependencies: .empty
            ).detect()
        )

        let markdown = ProjectDocument(model: empty).markdown()

        #expect(markdown.hasPrefix("# Empty\n"))
        #expect(markdown.contains("Not enough in the project to describe its architecture."))
        #expect(markdown.hasSuffix("\n"))
    }
}

// MARK: - Command

/// Drives the real binary, because the part of `document` that can destroy
/// someone's work is the file handling, and that lives in the command.
@Suite("keel document")
struct DocumentCommandTests {

    private let console = Console(useColor: false)

    private func withGeneratedProject<T>(_ body: (URL) throws -> T) throws -> T {
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-document-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destination) }

        let configuration = ProjectConfiguration(
            name: try ProjectName("Probe"),
            bundleIdentifierPrefix: "com.acme",
            components: Set(Component.allCases)
        )
        let outcome = try ProjectGenerator(configuration: configuration, console: console)
            .generate(in: destination, initializeGit: false)
        return try body(outcome.projectDirectory)
    }

    @Test("Writes PROJECT.md into the project", .enabled(if: CLIRunner.hostReadsIOS, "The binary reads iOS projects on macOS only"))
    func writesTheDocument() throws {
        try withGeneratedProject { root in
            let result = try CLIRunner.run(["document", root.path])
            #expect(result.succeeded)

            let document = root.appendingPathComponent("PROJECT.md")
            let contents = try String(contentsOf: document, encoding: .utf8)
            #expect(ProjectDocument.isGenerated(contents))
        }
    }

    @Test("Replaces its own output without needing a flag", .enabled(if: CLIRunner.hostReadsIOS, "The binary reads iOS projects on macOS only"))
    func regeneratesInPlace() throws {
        try withGeneratedProject { root in
            let first = try CLIRunner.run(["document", root.path])
            #expect(first.succeeded)
            // Regenerating is routine; requiring --force for it would make the
            // command annoying enough to stop using.
            let second = try CLIRunner.run(["document", root.path])
            #expect(second.succeeded)
        }
    }

    @Test("Refuses to destroy a PROJECT.md somebody wrote by hand", .enabled(if: CLIRunner.hostReadsIOS, "The binary reads iOS projects on macOS only"))
    func refusesToOverwriteHandwrittenFiles() throws {
        try withGeneratedProject { root in
            let document = root.appendingPathComponent("PROJECT.md")
            let mine = "# Probe\n\nNotes I wrote myself.\n"
            try mine.write(to: document, atomically: true, encoding: .utf8)

            let result = try CLIRunner.run(["document", root.path])
            #expect(result.succeeded == false)
            #expect(result.combinedOutput.contains("--force"))
            // The refusal is only worth anything if the file really survives.
            let survived = try String(contentsOf: document, encoding: .utf8)
            #expect(survived == mine)

            let forced = try CLIRunner.run(["document", root.path, "--force"])
            #expect(forced.succeeded)
            let replaced = try String(contentsOf: document, encoding: .utf8)
            #expect(ProjectDocument.isGenerated(replaced))
        }
    }

    @Test("--stdout prints the document and writes nothing", .enabled(if: CLIRunner.hostReadsIOS, "The binary reads iOS projects on macOS only"))
    func printsWithoutWriting() throws {
        try withGeneratedProject { root in
            let result = try CLIRunner.run(["document", root.path, "--stdout"])
            #expect(result.succeeded)
            #expect(result.standardOutput.contains("## Architecture"))
            #expect(
                !FileManager.default.fileExists(
                    atPath: root.appendingPathComponent("PROJECT.md").path
                )
            )
        }
    }
}

// MARK: - Interpretation

/// The AI layer may interpret facts the deterministic core established. These
/// tests are mostly about what it is not allowed to do.
@Suite("AI-assisted documentation")
struct AIDocumentationTests {

    private let console = Console(useColor: false)

    private func model(
        components: Set<Component> = Set(Component.allCases)
    ) throws -> ProjectModel {
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-aidoc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destination) }

        let configuration = ProjectConfiguration(
            name: try ProjectName("Probe"),
            bundleIdentifierPrefix: "com.acme",
            components: components
        )
        let outcome = try ProjectGenerator(configuration: configuration, console: console)
            .generate(in: destination, initializeGit: false)
        return try ProjectScanner(root: outcome.projectDirectory).scan()
    }

    // MARK: Prompt

    @Test("The prompt carries derived facts and no source code")
    func sendsFactsNotCode() throws {
        let model = try model()
        let prompt = DocumentationPrompt(model: model).text()

        // Facts the document already shows.
        #expect(prompt.contains(model.architecture.summary))
        #expect(prompt.contains("Presentation: MVVM"))
        #expect(prompt.contains("Articles"))

        // Nothing that would only be in the source itself. Keel sends what it
        // derived, which is the whole privacy claim.
        #expect(!prompt.contains("import SwiftUI"))
        #expect(!prompt.contains("var body: some View"))
        #expect(!prompt.contains("func "))
    }

    @Test("The prompt forbids inventing and forbids guessing at undetermined facts")
    func instructsAgainstInvention() throws {
        let prompt = try DocumentationPrompt(model: model()).text()

        #expect(prompt.contains("do not invent"))
        #expect(prompt.contains("undetermined"))
        // Data, not prose to paste: Keel owns the Markdown.
        #expect(prompt.contains("single JSON object"))
        for field in ["overview", "dependencyFlow", "conventions", "boundaries",
                      "inconsistencies", "risks", "readingOrder", "legacyAreas", "questions"] {
            #expect(prompt.contains("\"\(field)\""), "prompt does not ask for \(field)")
        }
        // Interpretation and advice are asked for separately, so the agent is
        // never in a position to present one as the other.
        #expect(prompt.contains("Keep interpretation and advice apart"))
        #expect(prompt.contains("Only name types, features and folders that appear"))
    }

    @Test("Undetermined findings reach the prompt marked as undetermined")
    func marksUndeterminedFindings() throws {
        // A minimal project has several. The agent must be told they are
        // unknown rather than simply not told about them.
        let prompt = try DocumentationPrompt(model: model(components: [])).text()
        #expect(prompt.contains("Undetermined (undetermined)"))
    }

    @Test("What Keel already wrote is sent, so the agent does not write it twice")
    func sendsWhatIsAlreadyWritten() throws {
        let model = try model()
        let prompt = DocumentationPrompt(model: model).text()
        let context = ProjectContext(model: model)

        #expect(prompt.contains("ALREADY WRITTEN"))
        #expect(prompt.contains("Do not repeat what Keel has already written"))

        // Verbatim, because paraphrase is exactly what the agent must be able
        // to recognise. The prompt asks for `conventions` by name, so a
        // convention the document already states and the prompt withholds is
        // one the reader meets twice.
        let conventions = context.conventions()
        #expect(!conventions.isEmpty, "the fixture no longer states any convention")
        for convention in conventions {
            #expect(prompt.contains(convention), "withheld from the prompt: \(convention)")
        }

        for rule in context.architectureRules() {
            #expect(prompt.contains(rule), "withheld from the prompt: \(rule)")
        }
    }

    @Test("Concerns keel check already found are sent as things not to restate")
    func sendsKnownConcerns() throws {
        let model = try model()
        let prompt = DocumentationPrompt(model: model).text()
        let concerns = ProjectContext(model: model).concerns()

        // A generated project is clean, and saying so is the point: an agent
        // told only silence cannot tell a checked project from an unchecked
        // one, and fills `risks` with caution it has no basis for.
        if concerns.isEmpty {
            #expect(prompt.contains("Known concerns: none."))
        } else {
            for concern in concerns.prefix(5) {
                #expect(
                    prompt.contains(concern.message),
                    "withheld from the prompt: \(concern.message)"
                )
            }
        }
    }

    @Test("The prompt carries the imports the document's own table shows")
    func sendsMostImportedModules() throws {
        let model = try model()
        let prompt = DocumentationPrompt(model: model).text()

        #expect(prompt.contains("Most imported modules:"))
        for module in model.analysis.importCounts().prefix(3) {
            #expect(prompt.contains(module.module), "withheld from the prompt: \(module.module)")
        }
    }

    // MARK: Rendering

    @Test("An interpretation is fenced, attributed, and marked as unchecked")
    func fencesAndAttributes() throws {
        let interpretation = ProjectDocument.Interpretation(
            fields: ProjectInterpretation(overview: "A small application."),
            agentName: "Claude Code"
        )
        let markdown = try ProjectDocument(model: model(), interpretation: interpretation).markdown()

        #expect(markdown.contains(ProjectDocument.overviewStart))
        #expect(markdown.contains(ProjectDocument.overviewEnd))
        #expect(markdown.contains("Written by Claude Code"))
        // Unattributed prose in a file of measured facts reads as another fact.
        #expect(markdown.contains("it was not shown the source"))
        #expect(markdown.contains("not that its reasoning is right"))
        #expect(markdown.contains("A small application."))
    }

    @Test("Keel writes the headings, not the agent")
    func keelOwnsTheStructure() throws {
        let interpretation = ProjectDocument.Interpretation(
            fields: ProjectInterpretation(
                overview: "Overview.",
                dependencyFlow: "Flow.",
                conventions: ["One convention."],
                risks: ["One risk."],
                readingOrder: ["Start here."]
            ),
            agentName: "Agent"
        )
        let markdown = try ProjectDocument(model: model(), interpretation: interpretation).markdown()

        // The agent supplies field values; every heading around them is Keel's.
        for heading in ["### What this adds up to", "### How the dependencies run",
                        "### Conventions it appears to follow",
                        "### Worth being careful about", "### Where to start reading"] {
            #expect(markdown.contains(heading), "missing \(heading)")
        }

        // And every group says what kind of claim it is. "Consider exposing
        // authentication behind an abstraction" and "authentication is exposed
        // behind an abstraction" are one word apart in a skim.
        #expect(markdown.contains("*Inferred from the findings above — not measured.*"))
        #expect(markdown.contains("*Suggested — not a rule this project follows.*"))
    }

    @Test("An interpretation adds a section and changes nothing else")
    func leavesDerivedSectionsAlone() throws {
        let model = try model()
        let plain = ProjectDocument(model: model).markdown()
        let withAI = ProjectDocument(
            model: model,
            interpretation: .init(fields: ProjectInterpretation(overview: "Prose."), agentName: "Agent")
        ).markdown()

        #expect(!plain.contains(ProjectDocument.overviewStart))

        let start = try #require(withAI.range(of: ProjectDocument.overviewStart))
        let end = try #require(withAI.range(of: ProjectDocument.overviewEnd))
        var cut = end.upperBound
        if withAI[cut...].hasPrefix("\n\n") {
            cut = withAI.index(cut, offsetBy: 2)
        }
        var stripped = withAI
        stripped.removeSubrange(start.lowerBound..<cut)

        #expect(stripped == plain)
    }

    @Test("Without an interpretation the document is byte-identical to before the AI layer")
    func defaultIsUnchanged() throws {
        let model = try model()
        // Determinism is the default; --ai is the only thing that breaks it,
        // and only inside its own fence.
        #expect(ProjectDocument(model: model).markdown()
                == ProjectDocument(model: model, interpretation: nil).markdown())
    }
}

// MARK: - Command, with the AI flags

/// These run the real binary, so they point `XDG_CONFIG_HOME` at a temporary
/// directory. Reading the real config could find a selected agent and then run
/// it, which would spend someone's quota to satisfy a test suite.
@Suite("keel document --ai")
struct DocumentAICommandTests {

    private let console = Console(useColor: false)

    private func withProject<T>(_ body: (URL, [String: String]) throws -> T) throws -> T {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-aicli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let configuration = ProjectConfiguration(
            name: try ProjectName("Probe"),
            bundleIdentifierPrefix: "com.acme",
            components: Set(Component.allCases)
        )
        let outcome = try ProjectGenerator(configuration: configuration, console: console)
            .generate(in: root, initializeGit: false)

        let emptyConfig = root.appendingPathComponent("config")
        return try body(outcome.projectDirectory, ["XDG_CONFIG_HOME": emptyConfig.path])
    }

    @Test("--show-prompt prints what would be sent and sends nothing", .enabled(if: CLIRunner.hostReadsIOS, "The binary reads iOS projects on macOS only"))
    func showsPromptWithoutSending() throws {
        try withProject { root, environment in
            let result = try CLIRunner.run(
                ["document", root.path, "--show-prompt"], environment: environment
            )

            #expect(result.succeeded)
            #expect(result.standardOutput.contains("FACTS"))
            #expect(result.standardOutput.contains("do not invent"))
            #expect(result.standardOutput.contains("single JSON object"))
            // It is a dry run in both directions: no agent, and no file.
            #expect(!FileManager.default.fileExists(
                atPath: root.appendingPathComponent("PROJECT.md").path
            ))
        }
    }

    @Test("--ai without a selected agent stops rather than quietly writing the plain document", .enabled(if: CLIRunner.hostReadsIOS, "The binary reads iOS projects on macOS only"))
    func refusesWithoutAnAgent() throws {
        try withProject { root, environment in
            let result = try CLIRunner.run(
                ["document", root.path, "--ai"], environment: environment
            )

            // Ignoring the flag would be worse than failing: the user asked for
            // something and would get a file that does not contain it.
            #expect(result.succeeded == false)
            #expect(result.combinedOutput.contains("No AI agent is selected"))
        }
    }

    @Test("Without --ai nothing about the AI layer is reachable", .enabled(if: CLIRunner.hostReadsIOS, "The binary reads iOS projects on macOS only"))
    func defaultTouchesNoAgent() throws {
        try withProject { root, environment in
            let result = try CLIRunner.run(["document", root.path], environment: environment)

            #expect(result.succeeded)
            let contents = try String(
                contentsOf: root.appendingPathComponent("PROJECT.md"), encoding: .utf8
            )
            #expect(!contents.contains(ProjectDocument.overviewStart))
        }
    }
}

// MARK: - Validating what an agent hands back

/// The agent returns data and Keel writes the Markdown, so this is the layer
/// that has to survive an agent which ignores instructions.
@Suite("ProjectInterpretation")
struct ProjectInterpretationTests {

    @Test("A well-formed reply parses into fields")
    func parsesFields() throws {
        let parsed = try ProjectInterpretation.parse("""
            {"overview": "A small app.", "dataFlow": "View to view model.",
             "conventions": ["One."], "risks": ["Two."], "onboarding": ["Three."]}
            """)

        #expect(parsed.overview == "A small app.")
        // `dataFlow` and `onboarding` are the older key names, still accepted:
        // refusing a usable answer over the spelling of a key is pedantry.
        #expect(parsed.dependencyFlow == "View to view model.")
        #expect(parsed.conventions == ["One."])
        #expect(parsed.risks == ["Two."])
        #expect(parsed.readingOrder == ["Three."])
    }

    @Test("A fenced reply with preamble still parses")
    func toleratesWrapping() throws {
        // Wrapping JSON in a code block and a sentence is a formatting habit,
        // not a refusal, and failing on it would make the feature unusable.
        let parsed = try ProjectInterpretation.parse("""
            Sure! Here is the JSON:
            ```json
            {"overview": "A small app."}
            ```
            Let me know if you need more.
            """)

        #expect(parsed.overview == "A small app.")
    }

    @Test("Markdown an agent adds is stripped, because Keel owns the structure")
    func stripsMarkdown() throws {
        let parsed = try ProjectInterpretation.parse("""
            {"overview": "## Injected heading", "conventions": ["- bulleted", "**bold**"]}
            """)

        // A `##` arriving in a field would open a section indistinguishable
        // from one Keel wrote.
        #expect(parsed.overview == "Injected heading")
        #expect(parsed.conventions == ["bulleted", "bold"])
    }

    @Test("Blank and whitespace-only entries are dropped rather than rendered")
    func dropsEmptyEntries() throws {
        let parsed = try ProjectInterpretation.parse("""
            {"overview": "   ", "conventions": ["Real.", "   ", ""]}
            """)

        #expect(parsed.overview == nil)
        #expect(parsed.conventions == ["Real."])
    }

    @Test("One field cannot become the whole document")
    func enforcesLimits() throws {
        let long = String(repeating: "a", count: 5_000)
        let many = (1...40).map { "\"item \($0)\"" }.joined(separator: ",")
        let parsed = try ProjectInterpretation.parse(
            "{\"overview\": \"\(long)\", \"risks\": [\(many)]}"
        )

        let overview = try #require(parsed.overview)
        #expect(overview.count <= ProjectInterpretation.Limit.prose + 1)
        #expect(overview.hasSuffix("…"))
        #expect(parsed.risks.count == ProjectInterpretation.Limit.items)
    }

    @Test("A partial reply is a partial answer, not a failure")
    func acceptsPartialReplies() throws {
        let parsed = try ProjectInterpretation.parse("{\"risks\": [\"Only this.\"]}")

        #expect(parsed.overview == nil)
        #expect(parsed.risks == ["Only this."])
        #expect(!parsed.isEmpty)
    }

    @Test("A reply that is not the requested object is refused")
    func refusesProse() {
        #expect(throws: ProjectInterpretation.ParseError.notJSON) {
            try ProjectInterpretation.parse("Sure, here is a nice paragraph about your project.")
        }
        #expect(throws: ProjectInterpretation.ParseError.notJSON) {
            try ProjectInterpretation.parse("{ not json at all }")
        }
    }

    @Test("A reply with nothing usable in it is refused rather than rendered empty")
    func refusesEmptyObjects() {
        #expect(throws: ProjectInterpretation.ParseError.empty) {
            try ProjectInterpretation.parse("{}")
        }
        #expect(throws: ProjectInterpretation.ParseError.empty) {
            try ProjectInterpretation.parse("{\"overview\": \"\", \"risks\": []}")
        }
    }

    @Test("Fields round-trip through Codable")
    func isCodable() throws {
        let original = ProjectInterpretation(
            overview: "A.", dependencyFlow: "B.", conventions: ["C."],
            risks: ["D."], readingOrder: ["E."]
        )
        let data = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(ProjectInterpretation.self, from: data) == original)
    }
}

// MARK: - Freshness

/// A Markdown diff says lines moved; it cannot say a feature was added. The
/// fingerprint is what lets `--check` answer the second question.
@Suite("DocumentFingerprint")
struct DocumentFingerprintTests {

    private let console = Console(useColor: false)

    private func withProject<T>(_ body: (URL) throws -> T) throws -> T {
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-fresh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destination) }

        let configuration = ProjectConfiguration(
            name: try ProjectName("Probe"),
            bundleIdentifierPrefix: "com.acme",
            components: Set(Component.allCases)
        )
        let outcome = try ProjectGenerator(configuration: configuration, console: console)
            .generate(in: destination, initializeGit: false)
        return try body(outcome.projectDirectory)
    }

    @Test("A document carries a fingerprint that survives a round trip")
    func embedsAndExtracts() throws {
        try withProject { root in
            let model = try ProjectScanner(root: root).scan()
            let markdown = ProjectDocument(model: model).markdown()

            let extracted = try #require(DocumentFingerprint.extract(from: markdown))
            #expect(extracted == DocumentFingerprint(model: model))
            // Invisible when rendered: it lives in a comment.
            #expect(markdown.contains("<!-- keel:fingerprint "))
        }
    }

    @Test("An unchanged project reports no changes")
    func detectsNoChange() throws {
        try withProject { root in
            let model = try ProjectScanner(root: root).scan()
            let fingerprint = DocumentFingerprint(model: model)
            #expect(fingerprint.changes(to: fingerprint).isEmpty)
        }
    }

    @Test("Adding a feature is reported as adding that feature")
    func namesWhatChanged() throws {
        try withProject { root in
            let before = DocumentFingerprint(model: try ProjectScanner(root: root).scan())

            _ = try FeatureGenerator(
                model: try ProjectScanner(root: root).scan(), console: console
            ).generate(named: "Profile")

            let after = DocumentFingerprint(model: try ProjectScanner(root: root).scan())
            #expect(before.changes(to: after).contains("Added feature Profile"))
        }
    }

    @Test("Removals are reported too, not only additions")
    func reportsRemovals() throws {
        try withProject { root in
            let before = DocumentFingerprint(model: try ProjectScanner(root: root).scan())

            try FileManager.default.removeItem(
                at: root.appendingPathComponent("Probe/Features/Articles")
            )

            let after = DocumentFingerprint(model: try ProjectScanner(root: root).scan())
            #expect(before.changes(to: after).contains("Removed feature Articles"))
        }
    }

    @Test("An architecture verdict changing is a reason to re-read the document")
    func reportsArchitectureChanges() throws {
        let before = DocumentFingerprint(model: try model(architecture: "MVVM"))
        let after = DocumentFingerprint(model: try model(architecture: "UIKit MVC"))

        #expect(before.changes(to: after).contains {
            $0.contains("Presentation changed from MVVM to UIKit MVC")
        })
    }

    /// A model differing only in its presentation verdict.
    private func model(architecture value: String) throws -> ProjectModel {
        ProjectModel(
            name: "Probe", rootPath: "/tmp/Probe", workspacePath: nil,
            projects: [], schemes: [], dependencies: [], configurations: [],
            modules: [], features: [],
            source: SourceSummary(
                swiftFileCount: 1, lineCount: 1,
                importsSwiftUI: value == "MVVM", importsUIKit: value != "MVVM",
                usesObservationMacro: false, usesObservableObject: false,
                usesAsyncAwait: false, usesCombine: false,
                usesSwiftData: false, usesCoreData: false,
                usesSwiftTesting: false, usesXCTest: false
            ),
            analysis: SourceAnalysis(files: []),
            importGraph: ImportGraph(edges: [], isSingleModule: true),
            typeGraph: .empty,
            // Only the one dimension this test varies; the rest default to
            // undetermined rather than being spelled out as unknown.
            architecture: Architecture(
                presentation: Finding(
                    value: value == "MVVM" ? .mvvm : .mvc,
                    evidence: [.init("Fixed by the test.", basis: .observedFact)]
                )
            )
        )
    }

    @Test("A document with no fingerprint yields nothing rather than a guess")
    func refusesToGuess() {
        // Hand-written, or from a Keel too old to leave one. "Cannot tell" is
        // the honest answer and the command says so.
        #expect(DocumentFingerprint.extract(from: "# My notes\n\nWritten by hand.") == nil)
        #expect(DocumentFingerprint.extract(from: "<!-- keel:fingerprint not json -->") == nil)
    }
}

// MARK: - Context for whoever reads it next

/// Rules describe what the project does. A rule nobody follows is worse than no
/// rule, so these tests are mostly about what is *withheld*.
@Suite("ProjectContext")
struct ProjectContextTests {

    private let console = Console(useColor: false)

    private func context(
        components: Set<Component> = Set(Component.allCases),
        damage: (URL) throws -> Void = { _ in }
    ) throws -> ProjectContext {
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-context-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destination) }

        let configuration = ProjectConfiguration(
            name: try ProjectName("Probe"),
            bundleIdentifierPrefix: "com.acme",
            components: components
        )
        let outcome = try ProjectGenerator(configuration: configuration, console: console)
            .generate(in: destination, initializeGit: false)
        try damage(outcome.projectDirectory)
        return ProjectContext(model: try ProjectScanner(root: outcome.projectDirectory).scan())
    }

    @Test("Rules describe what this project actually does")
    func statesRealRules() throws {
        let rules = try context().architectureRules()

        #expect(rules.contains("View models are `@MainActor`."))
        #expect(rules.contains("Observable state lives in `@Observable` types."))
        #expect(rules.contains { $0.contains("AppContainer") })
        #expect(rules.contains("Persistence is SwiftData."))
    }

    @Test("A rule the project does not follow is withheld, not asserted")
    func withholdsUnfollowedRules() throws {
        let loosened = try context(damage: { root in
            // One view model that is not isolated makes "view models are
            // @MainActor" untrue, and printing it anyway would lead the next
            // person into the inconsistency.
            let directory = root.appendingPathComponent("Probe/Features/Loose")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try "import Foundation\n\nfinal class LooseViewModel {}\n".write(
                to: directory.appendingPathComponent("LooseViewModel.swift"),
                atomically: true, encoding: .utf8
            )
        })

        #expect(!loosened.architectureRules().contains("View models are `@MainActor`."))
    }

    @Test("A project without persistence or networking claims neither")
    func withholdsAbsentInfrastructure() throws {
        let rules = try context(components: []).architectureRules()

        #expect(!rules.contains { $0.contains("Persistence") })
        #expect(!rules.contains { $0.contains("APIClient") })
    }

    @Test("Prohibitions only cover conventions this project has")
    func scopesProhibitions() throws {
        let minimal = try context(components: []).prohibitions()
        // No view models here, so telling someone how to write one is noise.
        #expect(!minimal.contains { $0.contains("view model") })
        // "Do not" followed by "Run `keel check`" says the opposite of what is meant.
        #expect(!minimal.contains { $0.contains("keel check") })

        let full = try context().prohibitions()
        #expect(full.contains { $0.contains("view model") })
        #expect(full.contains { $0.contains("repository") })
    }

    @Test("Prohibitions match what the checker enforces")
    func prohibitionsAgreeWithTheChecker() throws {
        // If these came apart, following the document would fail the checker.
        let generated = try context()
        #expect(generated.concerns().isEmpty)
        #expect(generated.commands().contains { $0.command == "keel check" })
    }

    @Test("Start-here paths point at real roles, not at whatever matched first")
    func namesTheRightFiles() throws {
        let files = try context().importantFiles()
        let byPurpose = Dictionary(files.map { ($0.purpose, $0.path) }, uniquingKeysWith: { a, _ in a })

        // A nested `L10n.App` enum is not the app entry point.
        #expect(byPurpose["App entry point"] == "Probe/App/ProbeApp.swift")
        #expect(byPurpose["Composition root"] == "Probe/App/AppContainer.swift")
    }

    @Test("Commands name the project's own scheme")
    func buildsRealCommands() throws {
        let commands = try context().commands()
        #expect(commands.contains { $0.command.contains("-scheme Probe") })
        #expect(commands.contains { $0.command == "keel check" })
    }
}
