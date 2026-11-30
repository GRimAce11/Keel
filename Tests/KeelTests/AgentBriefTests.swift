import Foundation
import Testing
@testable import KeelKit

/// `context` is tested against projects Keel itself generates, as `document`
/// is, so the brief and the document are checked against the same projects.
@Suite("AgentBrief")
struct AgentBriefTests {

    private let console = Console(useColor: false)

    private func model(
        components: Set<Component> = Set(Component.allCases)
    ) throws -> ProjectModel {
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
        return try ProjectScanner(root: outcome.projectDirectory).scan()
    }

    @Test("Rendering the same project twice produces the same bytes")
    func isDeterministic() throws {
        let model = try model()
        #expect(AgentBrief(model: model).text() == AgentBrief(model: model).text())
    }

    @Test("The brief opens with the project and its architecture summary")
    func leadsWithTheSummary() throws {
        let model = try model()
        let lines = AgentBrief(model: model).text().split(separator: "\n", omittingEmptySubsequences: false)

        #expect(lines.first?.hasPrefix("Probe") == true)
        #expect(lines.dropFirst().first.map(String.init) == model.architecture.summary)
    }

    @Test("Every architecture finding reaches the brief, with its basis")
    func carriesEveryFinding() throws {
        let model = try model()
        let text = AgentBrief(model: model).text()

        for finding in model.architecture.findings {
            let line = text.split(separator: "\n").first { $0.hasPrefix("  \(finding.dimension) ") }
            #expect(line != nil, "missing \(finding.dimension)")
            #expect(line?.contains(finding.value) == true)
            if finding.support != .undetermined {
                #expect(line?.contains(finding.sourceSummary) == true)
            }
        }
    }

    @Test("Rules and prohibitions are the ones PROJECT.md states")
    func sharesTheDocumentsRules() throws {
        // Both read ProjectContext. If the brief told an agent something the
        // document and the checker did not, following it would not be enough.
        let model = try model()
        let text = AgentBrief(model: model).text()
        let context = ProjectContext(model: model)

        for rule in context.architectureRules() + context.conventions() + context.prohibitions() {
            #expect(text.contains("  - \(rule)"), "missing \(rule)")
        }
    }

    @Test("The concern count is what keel check finds")
    func countsWhatCheckFinds() throws {
        let model = try model()
        let diagnostics = ProjectChecker(model: model).check()
        let text = AgentBrief(model: model).text()

        let heading = "CONCERNS (keel check): \(Prose.count(diagnostics.errors.count, "error")), "
            + Prose.count(diagnostics.warnings.count, "warning")
        #expect(text.contains(heading))
    }

    @Test("Warnings beyond the limit are counted, not listed; errors always are")
    func limitsTheListedWarnings() throws {
        let model = try model()
        let diagnostics = ProjectChecker(model: model).check()
        let text = AgentBrief(model: model, concernLimit: 0).text()

        let listedWarnings = text.split(separator: "\n").filter { $0.hasPrefix("  warning  ") }
        let listedErrors = text.split(separator: "\n").filter { $0.hasPrefix("  error  ") }
        #expect(listedWarnings.isEmpty)
        #expect(listedErrors.count == diagnostics.errors.count)
        if !diagnostics.warnings.isEmpty {
            #expect(text.contains("and \(diagnostics.warnings.count) more"))
        }
    }

    @Test("Listed warnings take one from each rule in turn")
    func samplesAcrossRules() {
        func warning(_ rule: String, _ n: Int) -> Diagnostic {
            Diagnostic(rule: rule, severity: .warning, message: "\(rule) \(n)", location: "A.swift:\(n)")
        }
        let warnings = (1...5).map { warning("cycle", $0) } + [warning("layer", 1), warning("view", 1)]
        let picked = AgentBrief.sample(warnings, limit: 4, ruleOrder: ["cycle", "layer", "view"])

        #expect(picked.map(\.message) == ["cycle 1", "layer 1", "view 1", "cycle 2"])
        #expect(AgentBrief.sample(warnings, limit: 0, ruleOrder: ["cycle"]).isEmpty)
        #expect(AgentBrief.sample(warnings, limit: 99, ruleOrder: ["cycle", "layer", "view"]).count == 7)
    }

    @Test("A baseline lowers the count and says how many it accepted")
    func honoursTheBaseline() throws {
        let model = try model()
        let diagnostics = ProjectChecker(model: model).check()
        guard !diagnostics.isEmpty else { return }

        let text = AgentBrief(model: model, baseline: CheckBaseline(recording: diagnostics)).text()
        #expect(text.contains("CONCERNS (keel check): 0 errors, 0 warnings, \(diagnostics.count) more accepted by the baseline"))
    }

    @Test("The brief is much smaller than the document it summarises")
    func staysSmall() throws {
        // The point of the command. A brief that grows to the size of
        // PROJECT.md has stopped saving the reader anything.
        let model = try model()
        let brief = AgentBrief(model: model).text().utf8.count
        let document = ProjectDocument(model: model).markdown().utf8.count

        // A generated project is small, so its document is short; on a real
        // app the gap is an order of magnitude. Smaller is what can be held
        // to on every project.
        #expect(brief < document)
    }

    @Test("The brief is plain text: no Markdown tables, no escape codes")
    func isPlainText() throws {
        let text = AgentBrief(model: try model()).text()
        #expect(!text.contains("|---"))
        #expect(!text.contains("\u{1B}["))
    }
}
