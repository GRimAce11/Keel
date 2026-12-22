import Foundation
import Testing
@testable import KeelKit

/// Asserts the promise each component makes: enabling it writes its files,
/// disabling it writes none of them.
///
/// "Networking = No" must not leave an APIClient.swift behind for someone to
/// delete — that is the difference between a generator and a template you
/// clone and prune.
@Suite("Component generation")
struct ComponentGenerationTests {

    private let console = Console(useColor: false)

    /// One file that exists if and only if the component was selected.
    private static let signatureFile: [Component: String] = [
        .networking: "MyApp/Core/Networking/APIClient.swift",
        .dependencyInjection: "MyApp/App/AppContainer.swift",
        .persistence: "MyApp/Core/Persistence/PersistenceController.swift",
        .authentication: "MyApp/Core/Authentication/AuthManager.swift",
        .keychain: "MyApp/Core/Storage/KeychainService.swift",
        .localization: "MyApp/Core/Localization/L10n.swift",
        .testing: "MyAppTests/MyAppTests.swift",
        .designSystem: "MyApp/DesignSystem/DSColors.swift",
        .exampleFeature: "MyApp/Features/Articles/Presentation/ArticleListView.swift",
    ]

    private func withGenerated<T>(
        components: Set<Component>,
        _ body: (URL) throws -> T
    ) throws -> T {
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-components-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destination) }

        let configuration = ProjectConfiguration(
            name: try ProjectName("MyApp"),
            bundleIdentifierPrefix: "com.acme",
            components: components
        )
        let generator = try ProjectGenerator(configuration: configuration, console: console)
        let outcome = try generator.generate(in: destination, initializeGit: false)
        return try body(outcome.projectDirectory)
    }

    private func exists(_ path: String, in root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    private func contents(of path: String, in root: URL) throws -> String {
        String(
            decoding: try Data(contentsOf: root.appendingPathComponent(path)),
            as: UTF8.self
        )
    }

    // MARK: - Inclusion

    @Test(
        "Enabling a component writes its files",
        arguments: ComponentGenerationTests.signatureFile.keys.sorted { $0.rawValue < $1.rawValue }
    )
    func componentIsWrittenWhenEnabled(component: Component) throws {
        // Dependencies come along, or resolution would drop the component.
        var components: Set<Component> = [component]
        components.formUnion(component.requires)

        try withGenerated(components: components) { root in
            let path = try #require(Self.signatureFile[component])
            #expect(exists(path, in: root), "\(component.rawValue) should write \(path)")
        }
    }

    // MARK: - Exclusion

    @Test(
        "Disabling a component writes none of its files",
        arguments: ComponentGenerationTests.signatureFile.keys.sorted { $0.rawValue < $1.rawValue }
    )
    func componentIsAbsentWhenDisabled(component: Component) throws {
        var components = Set(Component.allCases)
        components.remove(component)
        // Anything depending on it goes too, which resolution handles.

        try withGenerated(components: components) { root in
            let path = try #require(Self.signatureFile[component])
            #expect(!exists(path, in: root), "\(component.rawValue) should not write \(path)")
        }
    }

    @Test("A project with no components writes no component files at all")
    func minimalProjectHasNoComponentFiles() throws {
        try withGenerated(components: []) { root in
            for (component, path) in Self.signatureFile {
                #expect(!exists(path, in: root), "\(component.rawValue) leaked into a bare project")
            }
        }
    }

    // MARK: - Cross-module wiring

    @Test("The container only references services that were generated")
    func containerMatchesSelectedComponents() throws {
        // A container referring to a type that was never written would not
        // compile, and it is the file most likely to drift.
        try withGenerated(components: [.dependencyInjection]) { root in
            let container = String(
                decoding: try Data(contentsOf: root.appendingPathComponent("MyApp/App/AppContainer.swift")),
                as: UTF8.self
            )
            #expect(!container.contains("APIClient("))
            #expect(!container.contains("KeychainService("))
            #expect(!container.contains("PersistenceController"))
            #expect(!container.contains("AuthManager("))
        }
    }

    @Test("The container wires up every service that was generated")
    func containerWiresSelectedComponents() throws {
        try withGenerated(components: Set(Component.allCases)) { root in
            let container = String(
                decoding: try Data(contentsOf: root.appendingPathComponent("MyApp/App/AppContainer.swift")),
                as: UTF8.self
            )
            #expect(container.contains("APIClient("))
            #expect(container.contains("KeychainService("))
            #expect(container.contains("AuthManager("))
            // Auth must own the token provider — otherwise every request goes
            // out unauthenticated and nothing says why.
            #expect(container.contains("setTokenProvider"))
            #expect(container.contains("setUnauthorizedHandler"))
        }
    }

    @Test("The app entry point injects the container only when DI is selected")
    func appEntryInjectsContainerConditionally() throws {
        try withGenerated(components: [.dependencyInjection]) { root in
            let entry = String(
                decoding: try Data(contentsOf: root.appendingPathComponent("MyApp/App/MyAppApp.swift")),
                as: UTF8.self
            )
            #expect(entry.contains(".environment(container)"))
        }

        try withGenerated(components: []) { root in
            let entry = String(
                decoding: try Data(contentsOf: root.appendingPathComponent("MyApp/App/MyAppApp.swift")),
                as: UTF8.self
            )
            #expect(!entry.contains("AppContainer"))
            #expect(!entry.contains("SwiftData"))
        }
    }

    @Test("The example feature is reachable from the root view when selected")
    func exampleFeatureIsWiredIntoRootView() throws {
        try withGenerated(components: [.networking, .exampleFeature]) { root in
            let rootView = String(
                decoding: try Data(contentsOf: root.appendingPathComponent("MyApp/App/RootView.swift")),
                as: UTF8.self
            )
            // Generating the feature but never navigating to it would leave a
            // developer looking at the placeholder screen wondering where it went.
            #expect(rootView.contains("ArticleListView"))
        }
    }

    @Test("The root view falls back to a placeholder without the example feature")
    func rootViewFallsBackWithoutExample() throws {
        try withGenerated(components: []) { root in
            let rootView = String(
                decoding: try Data(contentsOf: root.appendingPathComponent("MyApp/App/RootView.swift")),
                as: UTF8.self
            )
            #expect(!rootView.contains("ArticleListView"))
            #expect(rootView.contains("Start building in RootView.swift"))
        }
    }

    @Test("The example feature layers Domain, Data and Presentation separately")
    func exampleFeatureIsLayered() throws {
        try withGenerated(components: [.networking, .exampleFeature]) { root in
            // The DTO/domain split is the point of the example: an API rename
            // should stop at the repository.
            for path in [
                "MyApp/Features/Articles/Domain/Article.swift",
                "MyApp/Features/Articles/Data/ArticleDTO.swift",
                "MyApp/Features/Articles/Data/ArticleRepository.swift",
                "MyApp/Features/Articles/Presentation/ArticleListViewModel.swift",
                "MyApp/Features/Articles/Presentation/ArticleDetailViewModel.swift",
            ] {
                #expect(exists(path, in: root), "expected \(path)")
            }
        }
    }

    @Test("Connectivity is observed, not used to gate requests")
    func networkMonitorDoesNotGateRequests() throws {
        try withGenerated(components: [.networking]) { root in
            let monitor = try contents(of: "MyApp/Core/Networking/NetworkMonitor.swift", in: root)
            // The routing table says a route exists, not that the internet is
            // reachable — a captive portal reports satisfied. The second
            // signal is what the first one cannot give.
            #expect(monitor.contains("isReachable"))

            // Code only — the client carries a comment naming the monitor, in
            // order to say why it does not consult it.
            let client = try contents(of: "MyApp/Core/Networking/APIClient.swift", in: root)
                .split(separator: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }

            // A pre-flight check is a second source of truth, stale by the
            // time it is read: it turns a VPN handoff into "no internet
            // connection" without ever attempting the request.
            #expect(!client.contains { $0.contains("NetworkMonitor") })
        }
    }

    @Test("Network failures are retried, and only where repeating is safe")
    func retryPolicyCoversTransportFailuresAndRespectsTheMethod() throws {
        try withGenerated(components: [.networking]) { root in
            let client = try contents(of: "MyApp/Core/Networking/APIClient.swift", in: root)
            let error = try contents(of: "MyApp/Core/Networking/APIError.swift", in: root)

            // A `URLError` used to be mapped and thrown straight away, so the
            // cases marked retryable for it never were.
            #expect(client.contains("failure = map(error)"))
            #expect(!client.contains("throw map(error)"))
            #expect(client.contains("failure.isRetryable(for: endpoint.method)"))

            // Both entry points share the one policy.
            #expect(client.components(separatedBy: "try await send(urlRequest").count == 3)

            #expect(error.contains("return method.isIdempotent"))
            #expect(error.contains("code >= 500 && method.isIdempotent"))
        }
    }

    @Test("The design system ships components, not only tokens")
    func designSystemShipsComponents() throws {
        // Tokens alone are a page of constants. The components are the part
        // that saves a developer writing retry, downsampling and a cache by
        // hand the first time a screen shows a remote photograph.
        try withGenerated(components: [.designSystem]) { root in
            for path in [
                "MyApp/DesignSystem/DSAsyncImage.swift",
                "MyApp/DesignSystem/DSImageLoader.swift",
                "MyApp/DesignSystem/DSShimmer.swift",
            ] {
                #expect(exists(path, in: root), "expected \(path)")
            }
        }
    }

    @Test("Typography tokens scale with Dynamic Type")
    func typographyTokensScale() throws {
        try withGenerated(components: [.designSystem]) { root in
            let typography = try contents(of: "MyApp/DesignSystem/DSTypography.swift", in: root)

            // Declarations only — the header comment names the fixed-size form
            // in order to warn against it.
            let tokens = typography
                .split(separator: "\n")
                .filter { $0.contains("static let") }

            #expect(!tokens.isEmpty)
            // A fixed point size ignores the reader's text size setting. A
            // token file that ships one teaches every screen to ignore it too.
            for token in tokens {
                #expect(!token.contains("Font.system(size:"), "fixed size in \(token)")
            }
        }
    }

    @Test("The example feature uses the design system when both are selected")
    func exampleFeatureUsesDesignSystem() throws {
        // Tokens nothing references are dead code, and the feature a developer
        // copies is where the habit is either set or lost.
        try withGenerated(components: [.networking, .exampleFeature, .designSystem]) { root in
            let list = try contents(of: "MyApp/Features/Articles/Presentation/ArticleListView.swift", in: root)
            #expect(list.contains("DSSpacing"))
            #expect(list.contains(".headlineSmall"))

            let detail = try contents(of: "MyApp/Features/Articles/Presentation/ArticleDetailView.swift", in: root)
            #expect(detail.contains("dsReadableText"))
        }
    }

    @Test("The example feature falls back to plain SwiftUI without the design system")
    func exampleFeatureCompilesWithoutDesignSystem() throws {
        // Referring to a token that was never written would not compile, which
        // is the cost of wiring the feature to the design system at all.
        try withGenerated(components: [.networking, .exampleFeature]) { root in
            for file in ["ArticleListView.swift", "ArticleDetailView.swift"] {
                let source = try contents(
                    of: "MyApp/Features/Articles/Presentation/\(file)",
                    in: root
                )
                #expect(!source.contains("DSSpacing"))
                #expect(!source.contains("DSColors"))
                #expect(!source.contains("dsReadableText"))
            }
        }
    }
}
