import Foundation
import Testing
@testable import KeelKit

/// Rules are tested by generating a real project and breaking it, rather than
/// by hand-building a model. A fixture assembled in memory can be made to
/// trigger any rule; a project that Keel itself wrote can only trigger the
/// ones that are really there.
@Suite("ProjectChecker")
struct ProjectCheckerTests {

    private let console = Console(useColor: false)

    /// Generates a project, optionally damages it, and checks the result.
    private func diagnostics(
        components: Set<Component> = Set(Component.allCases),
        damage: (URL) throws -> Void = { _ in }
    ) throws -> [Diagnostic] {
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-check-\(UUID().uuidString)")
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
        return ProjectChecker(model: try ProjectScanner(root: outcome.projectDirectory).scan()).check()
    }

    private func write(_ source: String, to path: String, in root: URL) throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try source.write(to: file, atomically: true, encoding: .utf8)
    }

    // MARK: - Language mode

    private static let handler = """
        import MediaPlayer

        @MainActor final class Player {
            func setUp(center: MPRemoteCommandCenter) {
                center.playCommand.addTarget { _ in .success }
            }
        }
        """

    private func useSwift5(in root: URL) throws {
        let file = root.appendingPathComponent("Probe.xcodeproj/project.pbxproj")
        let project = try String(contentsOf: file, encoding: .utf8)
        try project.replacingOccurrences(of: "SWIFT_VERSION = 6.0;", with: "SWIFT_VERSION = 5.0;")
            .write(to: file, atomically: true, encoding: .utf8)
    }

    private func trapPaths(_ found: [Diagnostic]) -> [String] {
        found.filter { $0.rule == "main-actor-callback-off-main" }
            .compactMap { $0.location?.split(separator: ":").first.map(String.init) }
            .sorted()
    }

    @Test("The main-actor callback trap is reported in Swift 6 mode only")
    func callbackTrapFollowsTheTargetLanguageMode() throws {
        let swift6 = try diagnostics { root in
            try write(Self.handler, to: "Probe/Player.swift", in: root)
        }
        #expect(trapPaths(swift6) == ["Probe/Player.swift"])

        let swift5 = try diagnostics { root in
            try write(Self.handler, to: "Probe/Player.swift", in: root)
            try useSwift5(in: root)
        }
        #expect(trapPaths(swift5).isEmpty)
    }

    @Test("The language mode is read from an .xcconfig and what it includes")
    func readsTheLanguageModeFromAnXCConfig() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-xcconfig-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        try write("SWIFT_VERSION = 5.0 // the app\n", to: "config/Base.xcconfig", in: root)
        try write(
            "#include \"Base.xcconfig\"\nSWIFT_VERSION[sdk=iphoneos*] = 6.0\n",
            to: "config/Debug.xcconfig", in: root
        )

        let file = root.appendingPathComponent("config/Debug.xcconfig")
        #expect(XCConfig.value(of: "SWIFT_VERSION", in: file) == "5.0")
        #expect(XCConfig.value(of: "PRODUCT_NAME", in: file) == nil)
    }

    @Test("A local package is judged by its own language mode")
    func callbackTrapFollowsTheLocalPackage() throws {
        let found = try diagnostics { root in
            try useSwift5(in: root)
            try write(
                """
                // swift-tools-version: 6.0
                import PackageDescription

                let package = Package(name: "Audio", targets: [
                    .target(name: "Audio"),
                    .target(name: "Legacy", swiftSettings: [.swiftLanguageMode(.v5)]),
                ])
                """,
                to: "Probe/Audio/Package.swift", in: root
            )
            try write(Self.handler, to: "Probe/Audio/Sources/Audio/Player.swift", in: root)
            try write(
                Self.handler.replacingOccurrences(of: "class Player", with: "class OldPlayer"),
                to: "Probe/Audio/Sources/Legacy/OldPlayer.swift", in: root
            )
        }
        #expect(trapPaths(found) == ["Probe/Audio/Sources/Audio/Player.swift"])
    }

    // MARK: - The baseline that matters

    @Test("What Keel generates satisfies what Keel checks")
    func generatedProjectsAreClean() throws {
        // If this ever fails, either a rule is wrong or the templates are. Both
        // are worth stopping for — shipping a generator whose output fails the
        // checker would make the checker impossible to take seriously.
        #expect(try diagnostics().isEmpty)
    }

    @Test("A minimal project is clean apart from having no tests")
    func minimalProjectOnlyLacksTests() throws {
        let found = try diagnostics(components: [])
        #expect(found.map(\.rule) == ["no-test-target"])
        #expect(found.first?.severity == .warning)
    }

    // MARK: - Errors

    @Test("An attribute without its framework is an error, not a suspicion")
    func flagsMissingImport() throws {
        let found = try diagnostics { root in
            // Exactly the case a compiler would catch — on a project that
            // compiles. This one does not, which is when Keel is useful.
            let file = root.appendingPathComponent("Probe/Core/Persistence/StoredItem.swift")
            let source = try String(contentsOf: file, encoding: .utf8)
                .replacingOccurrences(of: "import SwiftData\n", with: "")
            try source.write(to: file, atomically: true, encoding: .utf8)
        }

        let diagnostic = try #require(found.first { $0.rule == "missing-import" })
        #expect(diagnostic.severity == .error)
        #expect(diagnostic.message.contains("StoredItem"))
        #expect(diagnostic.location?.contains("StoredItem.swift") == true)
    }

    @Test("A scheme CI cannot see is an error")
    func flagsUnsharedScheme() throws {
        let found = try diagnostics { root in
            let shared = root.appendingPathComponent(
                "Probe.xcodeproj/xcshareddata/xcschemes/Probe.xcscheme"
            )
            let user = root.appendingPathComponent(
                "Probe.xcodeproj/xcuserdata/someone.xcuserdatad/xcschemes/Local.xcscheme"
            )
            try FileManager.default.createDirectory(
                at: user.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try FileManager.default.copyItem(at: shared, to: user)
        }

        let diagnostic = try #require(found.first { $0.rule == "scheme-not-shared" })
        #expect(diagnostic.severity == .error)
        #expect(diagnostic.message.contains("Local"))
    }

    // MARK: - Warnings

    @Test("A view model that is not isolated and cannot be observed is reported twice")
    func flagsViewModelProblems() throws {
        let found = try diagnostics { root in
            try write(
                """
                import Foundation

                final class LegacyViewModel {
                    var title = ""
                }
                """,
                to: "Probe/Features/Legacy/LegacyViewModel.swift",
                in: root
            )
        }

        let rules = found.map(\.rule)
        #expect(rules.contains("view-model-not-main-actor"))
        #expect(rules.contains("view-model-not-observable"))

        // Both rest on the name, so neither may claim to be an error.
        let viewModelRules = found.filter { $0.rule.hasPrefix("view-model") }
        #expect(viewModelRules.allSatisfy { $0.severity == .warning })
        // And each says why Keel might be wrong.
        #expect(found.first { $0.rule == "view-model-not-main-actor" }?
            .detail?.contains("may be wrong") == true)
    }

    @Test("A screen owning infrastructure is reported per import, with the file as location")
    func flagsViewImportingInfrastructure() throws {
        let found = try diagnostics { root in
            try write(
                """
                import SwiftUI
                import Network

                struct LegacyView: View {
                    var body: some View { Text("hi") }
                }
                """,
                to: "Probe/Features/Legacy/LegacyView.swift",
                in: root
            )
        }

        let diagnostic = try #require(found.first { $0.rule == "view-imports-infrastructure" })
        #expect(diagnostic.severity == .warning)
        #expect(diagnostic.message.contains("Network"))
        // The path belongs in the location, not repeated in the message.
        #expect(!diagnostic.message.contains("LegacyView.swift"))
        #expect(diagnostic.location?.contains("LegacyView.swift") == true)
    }

    @Test("A repository with nothing in front of it is reported")
    func flagsRepositoryWithoutProtocol() throws {
        let found = try diagnostics { root in
            try write(
                """
                import Foundation

                struct LegacyRepository {
                    func fetch() async throws -> [String] { [] }
                }
                """,
                to: "Probe/Features/Legacy/LegacyRepository.swift",
                in: root
            )
        }

        let diagnostic = try #require(found.first { $0.rule == "repository-without-protocol" })
        #expect(diagnostic.severity == .warning)
        #expect(diagnostic.message.contains("LegacyRepository"))
        // The generated ArticleRepository does conform to one, and must not be
        // caught by this.
        #expect(!found.contains { $0.message.contains("ArticleRepository") })
    }

    @Test("A conformance added in an extension counts as having a protocol")
    func acceptsConformanceViaExtension() throws {
        let found = try diagnostics { root in
            try write(
                """
                import Foundation

                protocol LegacyFetching {
                    func fetch() async throws -> [String]
                }

                struct LegacyRepository {
                    func fetch() async throws -> [String] { [] }
                }

                extension LegacyRepository: LegacyFetching {}
                """,
                to: "Probe/Features/Legacy/LegacyRepository.swift",
                in: root
            )
        }

        // Extensions are how a great deal of Swift declares conformance;
        // missing them would make the rule fire constantly and wrongly.
        #expect(!found.contains { $0.rule == "repository-without-protocol" })
    }

    // MARK: - Discipline

    @Test("Test doubles cannot trigger rules")
    func ignoresTestSources() throws {
        let found = try diagnostics { root in
            // A stub with the shape of every violation, in the test target.
            try write(
                """
                import Foundation

                final class StubViewModel {
                    var title = ""
                }

                struct StubRepository {
                    func fetch() async throws -> [String] { [] }
                }
                """,
                to: "ProbeTests/Support/StubViewModel.swift",
                in: root
            )
        }

        #expect(!found.contains { $0.message.contains("Stub") })
    }

    @Test("Only structural rules are allowed to be errors")
    func reservesErrorsForCertainty() throws {
        let found = try diagnostics { root in
            try write(
                "import Foundation\n\nfinal class LooseViewModel {}\n",
                to: "Probe/Features/Legacy/LooseViewModel.swift",
                in: root
            )
        }

        // The whole credibility of the command rests on this: a naming
        // convention never gets to fail someone's build.
        let conventionRules: Set<String> = [
            "view-model-not-main-actor", "view-model-not-observable",
            "repository-without-protocol", "inconsistent-feature-layers",
            "view-imports-infrastructure", "no-test-target",
        ]
        for diagnostic in found where conventionRules.contains(diagnostic.rule) {
            #expect(diagnostic.severity == .warning, "\(diagnostic.rule) must not be an error")
        }
    }

    // MARK: - Relationship rules

    @Test("A screen holding a stored model directly is an error, because both ends are certain")
    func viewReachingPersistenceIsAnError() throws {
        // The one case in this phase that earns an error: @Model is an
        // attribute and View is a conformance, so neither end is a guess about
        // what somebody called something.
        let found = try diagnostics { root in
            try write(
                """
                import SwiftUI
                import SwiftData

                struct StoredItemView: View {
                    let item: StoredItem
                    var body: some View { Text("x") }
                }
                """,
                to: "Probe/Features/Articles/Presentation/StoredItemView.swift",
                in: root
            )
        }

        let diagnostic = try #require(found.first { $0.rule == "view-reaches-persistence" })
        #expect(diagnostic.severity == .error)
        #expect(diagnostic.message.contains("StoredItemView"))
        #expect(diagnostic.evidence.contains { $0.statement.contains("StoredItem") })
    }

    @Test("A screen holding something only named like a client is a warning, not an error")
    func viewReachingNetworkingIsAWarningWhenNamingIsLoadBearing() throws {
        // `APIClient` is a client because of its suffix. The relationship is
        // certain; what the type is for is not, so this cannot fail a build.
        let found = try diagnostics { root in
            try write(
                """
                import SwiftUI

                struct FeedScreen: View {
                    let client: APIClient
                    var body: some View { Text("x") }
                }
                """,
                to: "Probe/Features/Articles/Presentation/FeedScreen.swift",
                in: root
            )
        }

        let diagnostic = try #require(found.first { $0.rule == "view-reaches-networking" })
        #expect(diagnostic.severity == .warning)
        #expect(diagnostic.evidence.first?.location.contains("FeedScreen.swift") == true)
    }

    @Test("A screen building something the project injects elsewhere is reported")
    func viewConstructingInfrastructure() throws {
        let found = try diagnostics { root in
            try write(
                """
                import SwiftUI

                struct RogueScreen: View {
                    private let repository = ArticleRepository(client: APIClient())
                    var body: some View { Text("x") }
                }
                """,
                to: "Probe/Features/Articles/Presentation/RogueScreen.swift",
                in: root
            )
        }

        let diagnostic = try #require(found.first { $0.rule == "view-constructs-infrastructure" })
        #expect(diagnostic.message.contains("RogueScreen"))
        #expect(!diagnostic.evidence.isEmpty)
    }

    @Test("Depending on a concrete repository rather than its protocol is reported")
    func concreteRepositoryDependency() throws {
        let found = try diagnostics { root in
            try write(
                """
                import Foundation

                struct ArticleExporter {
                    let repository: ArticleRepository
                }
                """,
                to: "Probe/Features/Articles/Domain/ArticleExporter.swift",
                in: root
            )
        }

        let diagnostic = try #require(found.first { $0.rule == "concrete-repository-dependency" })
        #expect(diagnostic.severity == .warning)
        #expect(diagnostic.message.contains("ArticleExporter"))
    }

    @Test("The composition root is exempt: knowing the concrete types is its job")
    func compositionRootMayKnowConcreteTypes() throws {
        // AppContainer constructs ArticleRepository in every generated project,
        // so if this exemption were missing the baseline would already fail.
        let found = try diagnostics()

        #expect(!found.contains {
            $0.rule == "concrete-repository-dependency" && $0.message.contains("AppContainer")
        })
    }

    @Test("A @Module may know concrete types and features: it wires them")
    func modulesAreExempt() throws {
        let found = try diagnostics { root in
            try write(
                """
                import Foundation

                @Module
                struct ArticleBindings {
                    let repository: ArticleRepository
                }
                """,
                to: "Probe/Core/ArticleBindings.swift",
                in: root
            )
        }

        #expect(!found.contains { $0.message.contains("ArticleBindings") })
        #expect(!found.contains { $0.rule == "shared-code-depends-on-feature" })
    }

    @Test("Shared code depending on a feature is reported, with a path")
    func sharedCodeDependingOnAFeature() throws {
        let found = try diagnostics { root in
            try write(
                """
                import Foundation

                enum Telemetry {
                    static var lastArticle: Article?
                }
                """,
                to: "Probe/Core/Telemetry.swift",
                in: root
            )
        }

        let diagnostic = try #require(found.first { $0.rule == "shared-code-depends-on-feature" })
        #expect(diagnostic.severity == .warning)
        #expect(diagnostic.path == ["Core", "Articles"])
        #expect(!diagnostic.evidence.isEmpty)
    }

    @Test("A cycle between features is reported with the loop as its path")
    func featureCycle() throws {
        // The relationship no import can show: both features compile into the
        // same module, so nothing crosses between them at the import level.
        let found = try diagnostics { root in
            try write(
                """
                import Foundation

                struct SettingsState {
                    var lastArticle: Article?
                }
                """,
                to: "Probe/Features/Settings/SettingsState.swift",
                in: root
            )
            try write(
                """
                import Foundation

                struct ArticleSettingsBridge {
                    var settings: SettingsState?
                }
                """,
                to: "Probe/Features/Articles/Domain/ArticleSettingsBridge.swift",
                in: root
            )
        }

        let diagnostic = try #require(found.first { $0.rule == "feature-dependency-cycle" })
        #expect(diagnostic.severity == .warning)
        #expect(Set(diagnostic.path ?? []) == ["Articles", "Settings"])
    }

    @Test("A layer pointing back outwards is reported")
    func layerInversion() throws {
        let found = try diagnostics { root in
            try write(
                """
                import Foundation

                struct ArticlePresenterHandle {
                    var view: ArticleListView?
                }
                """,
                to: "Probe/Features/Articles/Domain/ArticlePresenterHandle.swift",
                in: root
            )
        }

        let diagnostic = try #require(found.first { $0.rule == "layer-inversion" })
        #expect(diagnostic.severity == .warning)
        #expect(diagnostic.message.contains("Domain"))
    }

    @Test("A view model observing against the project's own convention is reported")
    func inconsistentObservation() throws {
        // The generated project is @Observable throughout, so an
        // ObservableObject view model departs from a convention it established.
        let found = try diagnostics { root in
            try write(
                """
                import Foundation
                import Combine

                @MainActor
                final class LegacyViewModel: ObservableObject {
                    @Published var title = ""
                }
                """,
                to: "Probe/Features/Articles/Presentation/LegacyViewModel.swift",
                in: root
            )
        }

        let diagnostic = try #require(found.first { $0.rule == "view-model-observation-inconsistent" })
        #expect(diagnostic.severity == .warning)
        #expect(diagnostic.message.contains("LegacyViewModel"))
    }

    // MARK: - The severity contract

    @Test("Every rule the checker can emit is in the catalogue")
    func everyRuleIsExplained() throws {
        // `--explain` reads from the catalogue, so a rule missing from it would
        // fire with no explanation and no severity policy.
        let emitted = Set(try relationshipDiagnostics().map(\.rule))
            .union(try diagnostics(components: []).map(\.rule))
        let catalogued = Set(CheckRules.all.map(\.id))

        #expect(emitted.subtracting(catalogued).isEmpty,
                "not in CheckRules: \(emitted.subtracting(catalogued).sorted())")
    }

    @Test("Nothing resting on a name is allowed to be an error")
    func namingNeverFailsABuild() throws {
        // The whole credibility of the command. A finding where any leg is a
        // naming convention is a warning, whatever the rule thinks.
        for diagnostic in try relationshipDiagnostics() where diagnostic.severity == .error {
            let rule = try #require(CheckRules.rule(diagnostic.rule))
            #expect(rule.severityPolicy.contains("Error"),
                    "\(diagnostic.rule) produced an error but its policy does not allow one")
        }
    }

    /// A project damaged in several ways at once, for the contract tests.
    private func relationshipDiagnostics() throws -> [Diagnostic] {
        try diagnostics { root in
            try write(
                """
                import SwiftUI
                import SwiftData

                struct StoredItemView: View {
                    let item: StoredItem
                    let client: APIClient
                    var body: some View { Text("x") }
                }
                """,
                to: "Probe/Features/Articles/Presentation/StoredItemView.swift",
                in: root
            )
            try write(
                "import Foundation\n\nenum Telemetry { static var a: Article? }\n",
                to: "Probe/Core/Telemetry.swift",
                in: root
            )
        }
    }

    @Test("Findings are ordered errors first, then stably")
    func ordersFindings() {
        let unordered = [
            Diagnostic(rule: "z-rule", severity: .warning, message: "w"),
            Diagnostic(rule: "a-rule", severity: .error, message: "e"),
            Diagnostic(rule: "a-rule", severity: .warning, message: "w2"),
        ]
        let ordered = unordered.ordered()

        #expect(ordered.map(\.severity) == [.error, .warning, .warning])
        #expect(ordered.map(\.rule) == ["a-rule", "a-rule", "z-rule"])
        #expect(ordered.errors.count == 1)
        #expect(ordered.warnings.count == 2)
    }

    @Test("Diagnostics round-trip through Codable, for --json")
    func isCodable() throws {
        let found = try diagnostics(components: [])
        let data = try JSONEncoder().encode(found)
        #expect(try JSONDecoder().decode([Diagnostic].self, from: data) == found)
    }
}

// MARK: - Doctor

@Suite("Doctor")
struct DoctorTests {

    @Test(
        "A version is read from whatever wording the toolchain uses",
        arguments: [
            ("Apple Swift version 6.1.2 (swiftlang-6.1.2)", "6.1.2"),
            ("Swift version 6.0 (swift-6.0-RELEASE)", "6.0"),
            ("swift-driver version: 1.1 Apple Swift version 6.3.3 (x)", "6.3.3"),
        ]
    )
    func parsesVersions(text: String, expected: String) {
        // The third case is the one that matters: the driver prints its own
        // version first, as "version:" with a colon, which the pattern does not
        // match — so the compiler's version is what comes back.
        #expect(Doctor.version(in: text) == expected)
    }

    @Test("Text with no version yields nothing rather than a guess")
    func refusesToInventAVersion() {
        #expect(Doctor.version(in: "command not found") == nil)
        #expect(Doctor.version(in: "") == nil)
    }

    @Test("Diagnosis runs without a project and reports on the toolchain alone")
    func worksWithoutAProject() {
        // `keel doctor` in an empty directory is a reasonable way to ask
        // whether the machine is ready at all, so a missing project is not an
        // error.
        let diagnostics = Doctor(model: nil).diagnose()
        #expect(!diagnostics.contains { $0.rule == "no-app-target" })
    }

    @Test("Swift is found on a machine that just compiled this test")
    func findsSwift() {
        // Tautological in the best way: if swift were missing, nothing here
        // would be running.
        #expect(Doctor.swiftVersion() != nil)
        #expect(!Doctor(model: nil).diagnose().contains { $0.rule == "swift-missing" })
    }
}
