import Foundation
import Testing
@testable import KeelKit

/// `where` and `impact` are read against a project Keel generates, which has a
/// networking client behind a protocol, a composition root and a feature, so
/// every part of both answers has something real to say.
@Suite("Queries")
struct QueryTests {

    private static let console = Console(useColor: false)

    private static func model() throws -> ProjectModel {
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-query-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destination) }

        let configuration = ProjectConfiguration(
            name: try ProjectName("Probe"),
            bundleIdentifierPrefix: "com.acme",
            components: Set(Component.allCases)
        )
        let outcome = try ProjectGenerator(configuration: configuration, console: console)
            .generate(in: destination, initializeGit: false)
        return try ProjectScanner(root: outcome.projectDirectory).scan()
    }

    // MARK: - where

    @Test("Every declared type is found where it is declared")
    func findsEveryDeclaration() throws {
        let model = try Self.model()
        let lookup = SymbolLookup(model: model)

        for declaration in model.analysis.declaredTypes {
            let result = lookup.find(declaration.name)
            #expect(result.matches.contains { $0.location == "\(declaration.path):\(declaration.line)" },
                    "missing \(declaration.name)")
        }
    }

    @Test("used by and uses are the type graph's edges, without the type itself")
    func relatedTypesComeFromTheGraph() throws {
        let model = try Self.model()
        let match = try #require(SymbolLookup(model: model).find("APIClient").matches.first)
        let graph = model.typeGraph

        #expect(match.usedBy == Set(graph.references(to: "APIClient").map(\.from)).subtracting(["APIClient"]).sorted())
        #expect(match.uses == Set(graph.references(from: "APIClient").map(\.to)).subtracting(["APIClient"]).sorted())
        #expect(match.inherits.contains("APIClientProtocol"))
    }

    @Test("A name that matches nothing offers near spellings")
    func suggestsNearMisses() throws {
        let result = SymbolLookup(model: try Self.model()).find("APIClent")
        #expect(result.matches.isEmpty)
        #expect(result.suggestions.contains("APIClient"))
    }

    @Test("A bare name finds a nested type; a qualified one must match in full")
    func matchesNestedNames() {
        #expect(SymbolLookup.matches("Outer.Inner", "Inner"))
        #expect(SymbolLookup.matches("Inner", "Inner"))
        #expect(!SymbolLookup.matches("Outer.Inner", "Other.Inner"))
        #expect(!SymbolLookup.matches("OuterInner", "Inner"))
    }

    @Test("Edit distance")
    func editDistance() {
        #expect(SymbolLookup.distance("profle", "profile") == 1)
        #expect(SymbolLookup.distance("", "abc") == 3)
        #expect(SymbolLookup.distance("same", "same") == 0)
    }

    // MARK: - impact

    @Test("Direct dependents are exactly the types that refer to the target")
    func directIsTheIncomingEdges() throws {
        let model = try Self.model()
        let result = ImpactAnalysis(model: model).analyse("APIClient")
        let expected = Set(model.typeGraph.references(to: "APIClient").map(\.from)).subtracting(["APIClient"])

        #expect(Set(result.direct.map(\.name)) == expected)
        #expect(result.direct.allSatisfy { !$0.how.isEmpty && $0.location.contains(".swift:") })
    }

    @Test("Each level reaches only types not already counted")
    func levelsDoNotRepeat() throws {
        let result = ImpactAnalysis(model: try Self.model(), depth: 4).analyse("APIClient")
        let all = result.direct.map(\.name) + result.indirect.flatMap { $0 }
        #expect(all.count == Set(all).count)
        #expect(!all.contains("APIClient"))
    }

    @Test("Depth 1 is direct dependents only")
    func depthOne() throws {
        let result = ImpactAnalysis(model: try Self.model(), depth: 1).analyse("APIClient")
        #expect(result.indirect.isEmpty)
    }

    @Test("Users of a protocol the target conforms to are reported, conformers are not")
    func reachesThroughProtocols() throws {
        let model = try Self.model()
        let result = ImpactAnalysis(model: model).analyse("APIClient")
        let reach = try #require(result.viaProtocols.first { $0.protocol == "APIClientProtocol" })

        let conformers = model.typeGraph.references(to: "APIClientProtocol")
            .filter { $0.kind == .conformance || $0.kind == .inheritsOrConforms }.map(\.from)
        #expect(!reach.dependents.isEmpty)
        #expect(Set(reach.dependents).isDisjoint(with: conformers))
        #expect(!reach.dependents.contains("APIClient"))
    }

    @Test("A file stands for every type declared in it")
    func resolvesFiles() throws {
        let model = try Self.model()
        let node = try #require(model.typeGraph.node(named: "APIClient"))
        let inFile = Set(model.typeGraph.nodes.filter { $0.path == node.path }.map(\.name))

        let result = ImpactAnalysis(model: model).analyse(node.path)
        #expect(Set(result.targets.map { String($0.split(separator: " ")[0]) }) == inFile)

        // The file name alone is enough when it is unique.
        let byName = ImpactAnalysis(model: model).analyse("APIClient.swift")
        #expect(byName.targets == result.targets)
    }

    @Test("Nothing found is said, with suggestions, rather than an empty report")
    func reportsNothingFound() throws {
        let model = try Self.model()
        let analysis = ImpactAnalysis(model: model)
        let result = analysis.analyse("APIClent")

        #expect(result.targets.isEmpty)
        #expect(result.suggestions.contains("APIClient"))
        #expect(analysis.text(for: result).contains("Did you mean: APIClient"))
    }

    @Test("The text says what references are, and stays small")
    func textIsHonestAndSmall() throws {
        let model = try Self.model()
        let analysis = ImpactAnalysis(model: model)
        let text = analysis.text(for: analysis.analyse("APIClient"))

        #expect(text.contains("not calls seen at runtime"))
        #expect(text.utf8.count < 4_000)
    }

    // MARK: - impact: tests

    @Test("Test files naming the target come first, then those reaching it through a dependent")
    func listsTestsToRun() throws {
        let model = try Self.model()
        let analysis = ImpactAnalysis(model: model)
        let result = analysis.analyse("ArticleRepository")

        #expect(result.hasTests)
        let first = try #require(result.tests.first)
        #expect(first.direct)
        #expect(first.mentions == ["ArticleRepository"])
        #expect(first.location.contains("Tests/"))
        #expect(analysis.text(for: result).contains("TESTS TO RUN"))
    }

    @Test("Where a test names the target, indirect ones are counted, not listed")
    func countsIndirectTests() throws {
        let analysis = ImpactAnalysis(model: try Self.model())
        let result = analysis.analyse("ArticleRepository")

        let namesTarget = result.tests.contains { $0.direct }
        #expect(namesTarget)
        #expect(!analysis.text(for: result).contains("  through "))
    }

    @Test("Tests stay out of the type graph")
    func testsStayOutOfTheGraph() throws {
        let model = try Self.model()

        #expect(!model.testReferences.isEmpty)
        #expect(model.testReferences.allSatisfy { SourceAnalysis.isTestPath($0.file) })
        #expect(!model.typeGraph.references.contains { SourceAnalysis.isTestPath($0.file) })
    }

    @Test("A test function outside any type still counts, under its file")
    func topLevelTestFunctions() {
        let source = """
            @Test func loads() {
                let repository = ArticleRepository()
            }
            """
        let analyzer = SwiftSourceAnalyzer()
        let inTests = analyzer.analyze(source: source, path: "AppTests/LoadingTests.swift")
        let inApp = analyzer.analyze(source: source, path: "App/Loading.swift")

        #expect(inTests.references.contains { $0.referenced == "ArticleRepository" && $0.owner == "LoadingTests" })
        #expect(inApp.references.isEmpty)
    }

    // MARK: - unmatched mentions

    @Test("A mention Keel cannot tie to the type is listed; a comment or a string is not")
    func listsUnmatchedMentions() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-unmatched-\(UUID().uuidString)")
        let sources = root.appendingPathComponent("Sources/App")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let files = [
            "Package.swift": """
                // swift-tools-version: 6.0
                import PackageDescription
                let package = Package(name: "App", targets: [.target(name: "App")])
                """,
            "Sources/App/Store.swift": "struct Store {}\n",
            "Sources/App/Screen.swift": "struct Screen { let store: Store }\n",
            "Sources/App/Global.swift": "// Shared.\nlet shared = Store()\n",
            "Sources/App/Notes.swift": "// Store\nlet note = \"Store\"\n",
        ]
        for (path, text) in files {
            try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }

        let model = try ProjectScanner(root: root).scan()
        let analysis = ImpactAnalysis(model: model)
        let result = analysis.analyse("Store")

        #expect(result.unmatched == ["Sources/App/Global.swift:2"])
        #expect(analysis.text(for: result).contains("NOT MATCHED"))
        #expect(SymbolLookup(model: model).find("Store").matches.first?.unmatched == result.unmatched)
    }

    @Test("A Kotlin import alone is not a mention to check")
    func kotlinImportsAreNotMentions() {
        let source = """
            import com.acme.Store

            // Store
            val shared = Store()
            """
        #expect(UnmatchedMentions.firstKotlinLine(writing: "Store", in: source) == 4)
        #expect(UnmatchedMentions.firstKotlinLine(writing: "Store", in: "import com.acme.Store\n") == nil)
    }

    @Test("A test naming only something further out is counted, not listed")
    func countsDistantTests() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-distant-\(UUID().uuidString)")
        let sources = root.appendingPathComponent("Sources/App")
        let tests = root.appendingPathComponent("Tests/AppTests")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tests, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let files = [
            "Package.swift": """
                // swift-tools-version: 6.0
                import PackageDescription
                let package = Package(name: "App", targets: [
                    .target(name: "App"),
                    .testTarget(name: "AppTests", dependencies: ["App"]),
                ])
                """,
            "Sources/App/Store.swift": "struct Store {}\n",
            "Sources/App/Service.swift": "struct Service { let store: Store }\n",
            "Sources/App/Screen.swift": "struct Screen { let service: Service }\n",
            "Tests/AppTests/ScreenTests.swift": "struct ScreenTests { let screen: Screen }\n",
            "Tests/AppTests/ServiceTests.swift": "struct ServiceTests { let service: Service }\n",
        ]
        for (path, text) in files {
            try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }

        let analysis = ImpactAnalysis(model: try ProjectScanner(root: root).scan())
        let result = analysis.analyse("Store")
        let text = analysis.text(for: result)

        #expect(result.tests.map(\.distant) == [false, true])
        #expect(text.contains("Tests/AppTests/ServiceTests.swift:1"))
        #expect(!text.contains("Tests/AppTests/ScreenTests.swift"))
        #expect(text.contains("1 more file names something further out"))
    }
}
