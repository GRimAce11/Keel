import Foundation
import Testing
@testable import KeelKit

/// `keel new` and `keel add feature` for Android. What is written is checked
/// here; that it builds is the CI job's to prove.
@Suite("Android generation")
struct AndroidGenerationTests {

    private let console = Console(useColor: false)
    private let sources = "app/src/main/java/com/acme/myapp"

    private func configuration(
        name: String = "MyApp",
        components: Set<Component> = Set(Component.allCases),
        prefix: String = "com.acme",
        minimumSDK: String = "26"
    ) throws -> ProjectConfiguration {
        ProjectConfiguration(
            name: try ProjectName(name),
            bundleIdentifierPrefix: prefix,
            components: components,
            platform: .android,
            minimumSDK: minimumSDK
        )
    }

    private func withProject(
        components: Set<Component> = Set(Component.allCases),
        _ body: (URL) throws -> Void
    ) throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-android-new-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let generator = try ProjectGenerator(
            configuration: try configuration(components: components), console: console
        )
        try body(generator.generate(in: directory, initializeGit: false).projectDirectory)
    }

    private func exists(_ path: String, in root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    private func text(_ path: String, in root: URL) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func expectFullyRendered(_ root: URL) {
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
        for case let file as URL in files {
            #expect(file.pathExtension != "tpl", "in \(file.lastPathComponent)")
            guard file.pathExtension != "jar", let text = try? String(contentsOf: file, encoding: .utf8)
            else { continue }
            #expect(text.range(of: "__[A-Z_]+__", options: .regularExpression) == nil, "in \(file.lastPathComponent)")
            #expect(!text.contains("keel:"), "in \(file.lastPathComponent)")
        }
    }

    // MARK: - New

    @Test("Writes a Gradle project with its wrapper and recommended layers")
    func writesProject() throws {
        try withProject { root in
            for path in [
                "settings.gradle.kts", "build.gradle.kts", "gradle/libs.versions.toml",
                "gradlew", "gradle/wrapper/gradle-wrapper.jar", ".gitignore",
                "app/src/main/AndroidManifest.xml",
                "\(sources)/MainActivity.kt",
                "\(sources)/di/AppContainer.kt",
                "\(sources)/features/articles/data/ArticleRepository.kt",
                "\(sources)/features/articles/domain/Article.kt",
                "\(sources)/features/articles/presentation/ArticleListViewModel.kt",
            ] {
                #expect(exists(path, in: root), "missing \(path)")
            }
            #expect(FileManager.default.isExecutableFile(atPath: root.appendingPathComponent("gradlew").path))
            expectFullyRendered(root)
        }
    }

    @Test("A minimal project has no component code or dependencies")
    func minimal() throws {
        try withProject(components: []) { root in
            #expect(!exists("\(sources)/di", in: root))
            #expect(!exists("\(sources)/core/network", in: root))
            #expect(!exists("\(sources)/features", in: root))
            #expect(!exists("app/src/test", in: root))
            let catalog = try text("gradle/libs.versions.toml", in: root)
            let manifest = try text("app/src/main/AndroidManifest.xml", in: root)
            #expect(!catalog.contains("room"))
            #expect(!manifest.contains("INTERNET"))
            expectFullyRendered(root)
        }
    }

    @Test("No third-party library is declared")
    func noThirdPartyLibraries() throws {
        try withProject { root in
            let catalog = try text("gradle/libs.versions.toml", in: root)
            for library in ["retrofit", "okhttp", "hilt", "dagger", "koin", "coil", "glide"] {
                #expect(!catalog.lowercased().contains(library))
            }
        }
    }

    @Test("A package name has no hyphens or keywords, and bad input is refused")
    func packageNames() throws {
        let spaced = try configuration(name: "My Cool App")
        let keyword = try ProjectName("New")
        #expect(spaced.bundleIdentifier == "com.acme.mycoolapp")
        #expect(keyword.packageSegment == "newapp")

        let valid = try configuration()
        #expect(valid.validationError == nil)

        for refused in [
            try configuration(prefix: "com.my-company"),
            try configuration(minimumSDK: "21"),
            try configuration(minimumSDK: "latest"),
        ] {
            #expect(refused.validationError != nil)
        }
    }

    // MARK: - Interview

    private struct PickAndroid: AnswerProvider {
        func text(_ question: String, default defaultValue: String) -> String { defaultValue }
        func confirm(_ question: String, detail: String?, default defaultValue: Bool) -> Bool { defaultValue }
        func choice(_ question: String, options: [String], default defaultIndex: Int) -> Int {
            options.firstIndex(of: "Android") ?? defaultIndex
        }
    }

    @Test("The platform is asked for, and iOS is the default when nobody answers")
    func asksForPlatform() throws {
        let name = try ProjectName("MyApp")
        let android = Interview(answers: PickAndroid(), console: console).run(name: name)
        #expect(android.platform == .android)
        #expect(android.minimumSDK == "26")

        let unanswered = Interview(answers: DefaultAnswers(), console: console).run(name: name)
        #expect(unanswered.platform == .iOS)
    }

    // MARK: - Add feature

    @Test("A feature lands beside the others, using the project's own API client")
    func addsFeature() throws {
        try withProject { root in
            let model = try ProjectScanner(root: root).scan()
            let outcome = try FeatureGenerator(model: model, console: console).generate(named: "orders")

            #expect(outcome.featurePath == "\(sources)/features/orders")
            let repository = try text("\(sources)/features/orders/data/OrdersRepository.kt", in: root)
            #expect(repository.contains("import com.acme.myapp.core.network.ApiClient"))
            #expect(exists("\(sources)/features/orders/presentation/OrdersScreen.kt", in: root))
            #expect(exists("app/src/test/java/com/acme/myapp/features/orders/OrdersTest.kt", in: root))
            expectFullyRendered(root)
        }
    }

    @Test("A project without networking gets a feature without it")
    func addsFeatureWithoutNetworking() throws {
        try withProject(components: []) { root in
            let model = try ProjectScanner(root: root).scan()
            _ = try FeatureGenerator(model: model, console: console).generate(named: "Orders")

            let repository = try text("\(sources)/features/orders/data/OrdersRepository.kt", in: root)
            #expect(!repository.contains("ApiClient"))
            #expect(!exists("app/src/test/java/com/acme/myapp/features/orders/OrdersTest.kt", in: root))
        }
    }
}
