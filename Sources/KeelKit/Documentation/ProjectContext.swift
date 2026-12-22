import Foundation

/// The part of `PROJECT.md` written for whoever reads it next — often a coding
/// agent, sometimes a new contributor.
///
/// Every rule here is a description of what the project already does, not a
/// preference Keel holds. "View models are @MainActor" is printed when this
/// project's view models are, and withheld when they are not — a rule nobody
/// follows is worse than no rule, because the next person will follow it into
/// an inconsistency.
///
/// The prohibitions come from `ProjectChecker`, and so does the list of current
/// concerns. That is deliberate: the things a reader is told not to do are
/// exactly the things `keel check` will object to, so following the document
/// and passing the checker cannot come apart.
public struct ProjectContext {

    public let model: ProjectModel

    public init(model: ProjectModel) {
        self.model = model
    }

    private var analysis: SourceAnalysis { model.analysis.excludingTests() }

    /// The declarations the type graph reads as view models.
    ///
    /// Asked of the graph rather than of a suffix, because the rules written
    /// here and the rules `check` enforces have to describe the same set of
    /// types. If the document promised "view models are @MainActor" about one
    /// set and the checker demanded it of another, following the document
    /// would not be enough to pass the checker — and that is the one thing
    /// these two are supposed to guarantee together.
    private var viewModels: [TypeDeclaration] {
        let names = model.typeGraph.names(inRole: .viewModel)
        return analysis.declaredTypes.filter { names.contains($0.name) }
    }

    // MARK: - Rules

    /// What the project does, stated as the rule it amounts to.
    public func architectureRules() -> [String] {
        var rules: [String] = []
        let architecture = model.architecture

        let android = model.platform == .android
        if !android, !viewModels.isEmpty, viewModels.allSatisfy({ $0.hasAttribute("MainActor") }) {
            rules.append("View models are `@MainActor`.")
        }

        switch (architecture.observation.value, android) {
        case (.observationMacro, false): rules.append("Observable state lives in `@Observable` types.")
        case (.observableObject, false): rules.append("Observable state lives in `ObservableObject` types.")
        case (.observationMacro, true): rules.append("Screen state is exposed as `StateFlow` or Compose state, not `LiveData`.")
        case (.observableObject, true): rules.append("Screen state is exposed as `LiveData`.")
        default: break
        }

        // The detector already worked out which type assembles the app, from
        // what it constructs. Searching for a `*Container` again would miss a
        // root called anything else and drop the rule without saying so.
        let hiltModules = analysis.declaredTypes.filter { $0.hasAttribute("Module") }.map(\.name).sorted()
        if android, !hiltModules.isEmpty {
            let shown = hiltModules.prefix(3).map { "`\($0)`" }
            let more = hiltModules.count > 3 ? " and \(hiltModules.count - 3) more" : ""
            rules.append("Dependencies are provided by DI modules (\(Prose.list(Array(shown)))\(more)) and injected through constructors.")
        } else if case .compositionRoot = architecture.wiring.value, let root = architecture.compositionRoot {
            rules.append("Dependencies are composed in `\(root)` and injected downwards.")
        }

        let names = Set(analysis.declaredTypes.map(\.name))
        if !android, names.contains("APIClientProtocol") || names.contains("APIClient") {
            rules.append("Networking goes through `APIClient`, not `URLSession` directly.")
        }

        let repositories = analysis.types(namedWithSuffix: "Repository")
            .filter { $0.kind != .protocolType }
        let protocols = analysis.declaredProtocolNames
        if !repositories.isEmpty, repositories.allSatisfy({ type in
            analysis.types.filter { $0.name == type.name }
                .flatMap(\.inheritedTypes)
                .contains(where: protocols.contains)
        }) {
            rules.append("Repositories sit behind \(android ? "an interface" : "a protocol"), so they can be stubbed in tests.")
        }

        if case .asyncAwait = architecture.concurrency.value {
            rules.append(android ? "Asynchronous work uses coroutines (`suspend`)." : "Asynchronous work uses `async`/`await`.")
        }

        switch architecture.persistence.value {
        case .swiftData: rules.append(android ? "Persistence is Room." : "Persistence is SwiftData.")
        case .coreData: rules.append(android ? "Persistence is Realm." : "Persistence is Core Data.")
        default: break
        }

        return rules
    }

    public func conventions() -> [String] {
        var conventions: [String] = []

        if case .featureBased = model.architecture.organisation.value {
            conventions.append("Code is organised by feature, not by layer.")
        }
        if case .layered = model.architecture.featureLayering.value,
           let layers = model.features.first?.layers, !layers.isEmpty {
            conventions.append(
                "Every feature is divided into \(Prose.list(layers.map { "`\($0)`" }))."
            )
        }
        if !viewModels.isEmpty {
            conventions.append("A screen's state type is named `<Feature>ViewModel`.")
        }
        if !analysis.types(namedWithSuffix: "Repository").isEmpty {
            conventions.append("A feature's data source is named `<Feature>Repository`.")
        }
        if model.source.usesSwiftTesting {
            conventions.append(model.platform == .android
                ? "Tests use JUnit 5 (`org.junit.jupiter`)."
                : "Tests use Swift Testing (`@Test`, `#expect`), not XCTest.")
        }

        return conventions
    }

    public func dependencyRules() -> [String] {
        guard !model.dependencies.isEmpty else {
            return [
                "There are no package dependencies. Everything is Foundation, SwiftUI and the SDKs."
            ]
        }
        return [
            "Packages in use: \(Prose.list(model.dependencies.map { "`\($0.name)`" }))."
        ]
    }

    /// Prohibitions, taken from the rules `keel check` enforces.
    ///
    /// Only rules that apply to this project appear: telling someone not to
    /// break a convention the project does not follow is noise.
    public func prohibitions() -> [String] {
        let android = model.platform == .android
        // A package has no schemes of its own to share.
        var rules = android || model.isSwiftPackage
            ? [] : ["Do not leave a scheme unshared — CI cannot build what it cannot see."]

        if !android, !viewModels.isEmpty {
            rules.append("Do not add a view model that is not `@MainActor`.")
            rules.append("Do not add a view model that nothing can observe.")
        }
        if !analysis.types(namedWithSuffix: "Repository").isEmpty {
            rules.append("Do not add a repository with no \(android ? "interface" : "protocol") in front of it.")
        }
        if !android, model.source.importsSwiftUI {
            rules.append("Do not import networking or storage in a file that declares a view.")
        }
        if model.source.usesSwiftData {
            rules.append("Do not use `@Model` in a file that does not import SwiftData.")
        }

        return rules
    }

    // MARK: - Working on it

    public func commands() -> [(command: String, purpose: String)] {
        var commands: [(String, String)] = []

        if model.platform == .android {
            commands.append(("./gradlew assembleDebug", "Build"))
            if !model.testTargets.isEmpty { commands.append(("./gradlew test", "Unit tests")) }
            commands.append(("keel check", "Validate against the rules above"))
            commands.append(("keel document --check", "Confirm this file is still current"))
            return commands
        }

        // `swift build` builds for the Mac, so it is offered only to a package
        // that says it runs there, or says nothing about where it runs.
        if model.isSwiftPackage, model.declaredPlatforms?.contains("macOS") ?? true {
            commands.append(("swift build", "Build"))
            if !model.testTargets.isEmpty { commands.append(("swift test", "Test")) }
        }

        if let scheme = model.schemes.first(where: \.isShared)?.name ?? model.schemes.first?.name {
            let destination = "-destination 'platform=iOS Simulator,name=iPhone 16'"
            commands.append((
                "xcodebuild build -scheme \(scheme) \(destination)", "Build"
            ))
            if !model.testTargets.isEmpty {
                commands.append((
                    "xcodebuild test -scheme \(scheme) \(destination)", "Test"
                ))
            }
        }

        commands.append(("keel check", "Validate against the rules above"))
        commands.append(("keel document --check", "Confirm this file is still current"))
        return commands
    }

    /// Where to start reading, by role rather than by guess.
    public func importantFiles() -> [(path: String, purpose: String)] {
        var files: [(String, String)] = []

        // Nested types are excluded: a `L10n.App` enum is not the app entry
        // point, and matching on the qualified name would say it was.
        let topLevel = analysis.declaredTypes.filter { !$0.name.contains(".") }

        func first(_ purpose: String, where match: (TypeDeclaration) -> Bool) {
            guard let type = topLevel.first(where: match) else { return }
            files.append((type.path, purpose))
        }

        first("App entry point") {
            $0.hasAttribute("main") || $0.name == "\(model.name)App"
                || $0.hasAttribute("HiltAndroidApp") || $0.inheritedTypes.contains("Application")
        }
        if model.platform == .android {
            first("Main activity") { $0.name == "MainActivity" }
        }
        first("First screen") { $0.name == "RootView" }
        first("Composition root") { $0.name == model.architecture.compositionRoot }
        first("Networking") { $0.name == "APIClient" }
        first("Screen state contract") { $0.name == "ViewState" }

        // Stable order, and no duplicate rows when one type matches twice.
        var seen = Set<String>()
        return files.filter { seen.insert($0.0).inserted }
    }

    /// What `keel check` says about the project right now.
    public func concerns() -> [Diagnostic] {
        ProjectChecker(model: model).check()
    }
}
