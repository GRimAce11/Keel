import Foundation
import Testing
@testable import KeelKit

/// Android is read from Kotlin sources and Gradle files. The Kotlin analyzer is
/// tested on snippets, the project scan on a small app written to disk with the
/// layout real Android projects use.
@Suite("Android")
struct AndroidTests {

    // MARK: - Kotlin analyzer

    private func analyze(_ source: String, path: String = "app/src/main/java/com/acme/A.kt") -> FileAnalysis {
        KotlinSourceAnalyzer().analyze(source: source, path: path)
    }

    private func references(_ file: FileAnalysis, from owner: String) -> [String: ReferenceKind] {
        Dictionary(file.references.filter { $0.owner == owner }.map { ($0.referenced, $0.kind) },
                   uniquingKeysWith: { first, _ in first })
    }

    @Test("Classes, interfaces, objects, enums and nested types are declared")
    func declarations() {
        let file = analyze("""
            class Outer { private enum class Mode { A } }
            interface Repository
            object Mapper
            data class Profile(val id: String)
            sealed interface State { data object Loading : State }
            """)
        let kinds = Dictionary(file.types.map { ($0.name, $0.kind) }, uniquingKeysWith: { first, _ in first })
        #expect(kinds["Outer"] == .classType)
        #expect(kinds["Outer.Mode"] == .enumeration)
        #expect(kinds["Repository"] == .protocolType)
        #expect(kinds["Mapper"] == .classType)
        #expect(kinds["Profile"] == .classType)
        #expect(kinds["State.Loading"] == .classType)
        #expect(file.types.first { $0.name == "Outer.Mode" }?.accessLevel == "private")
    }

    @Test("A comment before annotations does not lose them")
    func commentBeforeAnnotations() {
        let file = analyze("""
            class A {
            }
            // any comment
            @Module
            @InstallIn(SingletonComponent::class)
            object DevicesModule {
            }
            """)
        let module = file.types.first { $0.name == "DevicesModule" }
        #expect(module?.attributes == ["Module", "InstallIn"])
        #expect(module?.line == 4)
    }

    @Test("A supertype with a constructor call is a superclass; without one, an interface")
    func supertypes() {
        let file = analyze("class ProfileViewModel(val repo: ProfileRepository) : ViewModel(), Loadable<Profile>\n")
        let refs = references(file, from: "ProfileViewModel")
        #expect(refs["ViewModel"] == .inheritance)
        #expect(refs["Loadable"] == .conformance)
        #expect(refs["ProfileRepository"] == .initializerDependency)
        #expect(file.types.first?.inheritedTypes == ["ViewModel", "Loadable"])
    }

    @Test("Properties, parameters, returns, calls and member access are references")
    func bodyReferences() {
        let file = analyze("""
            class ProfileViewModel {
                private val cache: Map<String, Profile> = emptyMap()
                fun load(id: Id): Result<Profile> { return Result.success(ProfileMapper.map(Profile(id))) }
            }
            """)
        let refs = references(file, from: "ProfileViewModel")
        #expect(refs["Profile"] == .propertyType)
        #expect(refs["Id"] == .parameterType)
        #expect(refs["Result"] == .returnType)
        #expect(refs["ProfileMapper"] == .memberReference)
        #expect(file.references.contains { $0.owner == "ProfileViewModel" && $0.referenced == "Profile" && $0.kind == .constructorReference })
    }

    @Test("A top-level @Composable is a declaration of its own, and what it calls is referenced")
    func composables() {
        let file = analyze("""
            @Composable
            fun ProfileScreen(viewModel: ProfileViewModel = hiltViewModel()) { ProfileCard(viewModel.state) }
            fun helper() {}
            """)
        let screen = file.types.first { $0.name == "ProfileScreen" }
        #expect(screen?.kind == .function)
        #expect(screen?.attributes == ["Composable"])
        #expect(!file.types.contains { $0.name == "helper" })
        let refs = references(file, from: "ProfileScreen")
        #expect(refs["ProfileViewModel"] == .parameterType)
        #expect(refs["ProfileCard"] == .constructorReference)
    }

    @Test("Comments, constants and lower-case names are not references")
    func ignoresNoise() {
        let file = analyze("""
            // class Fake : ViewModel()
            class A { fun f() { val x = MAX_SIZE; log(TAG); helper.run() } }
            """)
        #expect(file.types.map(\.name) == ["A"])
        #expect(!file.references.contains { ["ViewModel", "MAX_SIZE", "TAG", "helper", "log"].contains($0.referenced) })
    }

    @Test("Import aliases resolve to the real name, and imports are packages")
    func imports() {
        let file = analyze("""
            import com.acme.core.network.ApiClient as Client
            import androidx.lifecycle.ViewModel
            class Repo(val client: Client)
            """)
        #expect(file.imports.map(\.module) == ["com.acme.core.network", "androidx.lifecycle"])
        #expect(references(file, from: "Repo")["ApiClient"] == .initializerDependency)
    }

    @Test("An extension function belongs to its receiver, and a companion to its class")
    func owners() {
        let file = analyze("""
            fun Profile.toDto(): ProfileDto = ProfileDto(id)
            class Repo {
                companion object {
                    fun make(): Repo = Repo(Api())
                }
            }
            """)
        #expect(references(file, from: "Profile")["ProfileDto"] == .returnType)
        #expect(references(file, from: "Repo")["Api"] == .constructorReference)
    }

    @Test("Suspend functions count as asynchronous")
    func suspendFunctions() {
        let file = analyze("interface Repo { suspend fun get(): Int; fun size(): Int }\n")
        #expect(file.functionCount == 2)
        #expect(file.asyncFunctionCount == 1)
    }

    @Test("Gradle test source sets are test paths")
    func testPaths() {
        #expect(SourceAnalysis.isTestPath("app/src/test/java/com/acme/RepoTest.kt"))
        #expect(SourceAnalysis.isTestPath("app/src/androidTest/java/com/acme/ScreenTest.kt"))
        #expect(!SourceAnalysis.isTestPath("app/src/main/java/com/acme/contest/Entry.kt"))
    }

    // MARK: - Gradle

    @Test("Modules are read from include, in both script dialects")
    func includes() {
        #expect(GradleProject.includedModules(in: """
            pluginManagement { repositories { google { content { includeGroupByRegex("com\\\\.android.*") } } } }
            include(":app")
            include(":core:designsystem", ":feature:profile")
            """) == [":app", ":core:designsystem", ":feature:profile"])
        #expect(GradleProject.includedModules(in: "include ':app', ':data'\n") == [":app", ":data"])
    }

    // MARK: - Project

    /// A small Android app on disk: an application module with features under
    /// `feature/`, a Hilt view model, a Compose screen, a repository behind an
    /// interface, a DI module, and a design-system library module.
    private static func project() throws -> (root: URL, cleanup: () -> Void) {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("keel-android-\(UUID().uuidString)")
        let root = base.appendingPathComponent("android")
        func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let pkg = "app/src/main/java/com/acme/shop"
        try write("settings.gradle.kts", """
            rootProject.name = "Shop"
            include(":app")
            include(":core:designsystem")
            """)
        try write("gradle/libs.versions.toml", """
            [versions]
            minSdk = "26"
            hilt = "2.52"
            [libraries]
            hilt-android = { module = "com.google.dagger:hilt-android", version.ref = "hilt" }
            compose-ui = { group = "androidx.compose.ui", name = "ui", version = "1.7.0" }
            unused-lib = { module = "com.example:unused", version = "1" }
            """)
        try write("app/build.gradle.kts", """
            plugins { alias(libs.plugins.android.application) }
            android { defaultConfig { applicationId = "com.acme.shop"; minSdk = libs.versions.minSdk.get().toInt() } }
            dependencies {
                implementation(project(":core:designsystem"))
                implementation(libs.hilt.android)
                implementation(libs.compose.ui)
                implementation("com.squareup.retrofit2:retrofit:2.11.0")
            }
            """)
        try write("core/designsystem/build.gradle.kts", "plugins { id(\"com.android.library\") }\n")
        try write("core/designsystem/src/main/java/com/acme/shop/designsystem/ShopButton.kt", """
            package com.acme.shop.designsystem
            import androidx.compose.runtime.Composable
            @Composable
            fun ShopButton(label: String) {}
            """)
        try write("\(pkg)/ShopApp.kt", """
            package com.acme.shop
            @HiltAndroidApp
            class ShopApp : Application()
            """)
        try write("\(pkg)/MainActivity.kt", """
            package com.acme.shop
            @AndroidEntryPoint
            class MainActivity : ComponentActivity()
            """)
        try write("\(pkg)/core/di/AppModule.kt", """
            package com.acme.shop.core.di
            @Module
            @InstallIn(SingletonComponent::class)
            object AppModule {
                @Provides fun cartRepository(api: CartApi): CartRepository = CartRepositoryImpl(api)
                @Provides fun cartApi(): CartApi = CartApi()
            }
            """)
        try write("\(pkg)/feature/cart/data/CartApi.kt", """
            package com.acme.shop.feature.cart.data
            class CartApi { suspend fun items(): List<String> = emptyList() }
            """)
        try write("\(pkg)/feature/cart/data/CartRepositoryImpl.kt", """
            package com.acme.shop.feature.cart.data
            class CartRepositoryImpl(private val api: CartApi) : CartRepository {
                override suspend fun items() = api.items()
            }
            """)
        try write("\(pkg)/feature/cart/domain/CartRepository.kt", """
            package com.acme.shop.feature.cart.domain
            interface CartRepository { suspend fun items(): List<String> }
            """)
        try write("\(pkg)/feature/cart/ui/CartViewModel.kt", """
            package com.acme.shop.feature.cart.ui
            import androidx.lifecycle.ViewModel
            import kotlinx.coroutines.flow.StateFlow
            @HiltViewModel
            class CartViewModel @Inject constructor(private val repository: CartRepository) : ViewModel() {
                val items: StateFlow<List<String>> = TODO()
            }
            """)
        try write("\(pkg)/feature/cart/ui/CartScreen.kt", """
            package com.acme.shop.feature.cart.ui
            import androidx.compose.runtime.Composable
            @Composable
            fun CartScreen(viewModel: CartViewModel = hiltViewModel()) { ShopButton("Pay") }
            """)
        try write("app/src/test/java/com/acme/shop/CartViewModelTest.kt", """
            package com.acme.shop
            import org.junit.Test
            class CartViewModelTest { @Test fun loads() { CartViewModel(FakeRepo()) } }
            class FakeRepo : CartRepository
            """)
        return (root, { try? FileManager.default.removeItem(at: base) })
    }

    @Test("An Android project is found from the folder above it and read as Android")
    func scansAndroid() throws {
        let (root, cleanup) = try Self.project()
        defer { cleanup() }
        let model = try ProjectScanner(root: root.deletingLastPathComponent()).scan()

        #expect(model.platform == .android)
        #expect(model.name == "Shop")
        #expect(model.source.swiftFileCount == 10)
        let app = try #require(model.allTargets.first { $0.name == "app" })
        #expect(app.productType == .application)
        #expect(app.bundleIdentifier == "com.acme.shop")
        #expect(app.deploymentTarget == "26")
        #expect(model.allTargets.first { $0.name == "core/designsystem" }?.productType == .framework)
        #expect(model.testTargets.map(\.name) == ["app/src/test"])
        // Libraries the build names, resolved through the catalog; never the unused one.
        #expect(model.dependencies.map(\.name) == [
            "androidx.compose.ui:ui", "com.google.dagger:hilt-android", "com.squareup.retrofit2:retrofit",
        ])
        #expect(model.dependencies.first { $0.name == "com.google.dagger:hilt-android" }?.requirement == "2.52")
    }

    @Test("Modules, features and roles follow Android's conventions")
    func layoutAndRoles() throws {
        let (root, cleanup) = try Self.project()
        defer { cleanup() }
        let model = try ProjectScanner(root: root).scan()

        #expect(model.features.map(\.name) == ["cart"])
        #expect(model.features.first?.layers == ["data", "domain", "ui"])
        #expect(model.modules.map(\.name).contains("core:designsystem"))

        let roles = Dictionary(model.typeGraph.nodes.map { ($0.name, $0.role) }, uniquingKeysWith: { first, _ in first })
        #expect(roles["CartViewModel"] == .viewModel)
        #expect(roles["CartScreen"] == .view)
        #expect(roles["ShopButton"] == .view)
        #expect(roles["MainActivity"] == .viewController)
        #expect(roles["AppModule"] == .container)
        #expect(roles["CartRepository"] == .repository)
        // Test doubles stay out of the graph.
        #expect(roles["FakeRepo"] == nil)

        #expect(model.typeGraph.references.contains { $0.from == "CartScreen" && $0.to == "CartViewModel" })
        #expect(model.typeGraph.references.contains { $0.from == "CartScreen" && $0.to == "ShopButton" })
        #expect(model.typeGraph.references.contains { $0.from == "CartViewModel" && $0.to == "CartRepository" && $0.kind == .initializerDependency })
    }

    @Test("The architecture is reported in Android's words")
    func architecture() throws {
        let (root, cleanup) = try Self.project()
        defer { cleanup() }
        let architecture = try ProjectScanner(root: root).scan().architecture

        #expect(architecture.platform == .android)
        #expect(architecture.presentation.value == .mvvm)
        #expect(architecture.uiCoexistence.value == .swiftUIOnly)
        #expect(architecture.concurrency.value == .asyncAwait)
        #expect(architecture.observation.value == .observationMacro)
        #expect(architecture.compositionRoot == "AppModule")
        #expect(architecture.summary.hasPrefix("Compose MVVM"))
        let values = architecture.findings.map(\.value).joined(separator: " ")
        #expect(values.contains("Jetpack Compose"))
        #expect(values.contains("Coroutines"))
        #expect(!values.contains("SwiftUI"))
    }

    @Test("The brief, check and where speak Kotlin, and skip iOS-only rules")
    func speaksKotlin() throws {
        let (root, cleanup) = try Self.project()
        defer { cleanup() }
        let model = try ProjectScanner(root: root).scan()

        let brief = AgentBrief(model: model).text()
        #expect(brief.contains("Kotlin files"))
        #expect(brief.contains("min SDK 26"))
        for iOSWord in ["Swift file", "@MainActor", "scheme", "XCTest", "async`/`await", "protocol"] {
            #expect(!brief.contains(iOSWord), "brief mentions \(iOSWord)")
        }
        let iOSRules: Set<String> = ["view-model-not-main-actor", "view-model-not-observable", "scheme-not-shared",
                                     "missing-import", "view-imports-infrastructure", "view-model-observation-inconsistent"]
        #expect(ProjectChecker(model: model).check().allSatisfy { !iOSRules.contains($0.rule) })

        let lookup = SymbolLookup(model: model)
        #expect(lookup.find("CartRepository").matches.first?.kind == "interface")
        #expect(lookup.find("CartScreen").matches.first?.kind == "composable function")
    }

    @Test("--platform chooses where a folder holds both, and the brief names the other")
    func choosesPlatform() throws {
        let (root, cleanup) = try Self.project()
        defer { cleanup() }
        let monorepo = root.deletingLastPathComponent()
        let ios = monorepo.appendingPathComponent("ios/Shop.xcodeproj")
        try FileManager.default.createDirectory(at: ios, withIntermediateDirectories: true)
        try "// !$*UTF8*$!\n{ objectVersion = 77; objects = { }; rootObject = X; }\n"
            .write(to: ios.appendingPathComponent("project.pbxproj"), atomically: true, encoding: .utf8)

        let chosen = try ProjectScanner(root: monorepo).scan()
        #expect(chosen.platform == .iOS)
        #expect(chosen.alsoFound == .android)
        #expect(AgentBrief(model: chosen).text().contains("--platform android"))

        let android = try ProjectScanner(root: monorepo, platform: .android).scan()
        #expect(android.platform == .android)
        #expect(android.alsoFound == nil)
    }

    @Test("A server that reads Android only refuses platform ios and reads Android in a monorepo")
    func androidOnlyServer() throws {
        let (root, cleanup) = try Self.project()
        defer { cleanup() }
        let monorepo = root.deletingLastPathComponent()
        let ios = monorepo.appendingPathComponent("ios/Shop.xcodeproj")
        try FileManager.default.createDirectory(at: ios, withIntermediateDirectories: true)
        try "// !$*UTF8*$!\n{ objectVersion = 77; objects = { }; rootObject = X; }\n"
            .write(to: ios.appendingPathComponent("project.pbxproj"), atomically: true, encoding: .utf8)

        let server = MCPServer(workingDirectory: monorepo, readsIOS: false)
        func call(_ arguments: String) -> String {
            server.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"keel_context","arguments":"# + arguments + "}}") ?? ""
        }
        #expect(call("{}").contains("Shop · Android"))
        let refused = call(#"{"platform":"ios"}"#)
        #expect(refused.contains("needs macOS"))
        #expect(refused.contains(#""isError":true"#))
    }

    @Test("The MCP server reads Android projects, and rescans when Kotlin changes")
    func servesAndroid() throws {
        let (root, cleanup) = try Self.project()
        defer { cleanup() }
        let server = MCPServer(workingDirectory: root)
        func call(_ arguments: String) -> String {
            server.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"keel_where","arguments":"# + arguments + "}}") ?? ""
        }
        #expect(call(#"{"names":["CartViewModel"]}"#).contains("CartViewModel.kt"))
        try "class JustAdded\n".write(to: root.appendingPathComponent("app/src/main/java/com/acme/shop/JustAdded.kt"),
                                     atomically: true, encoding: .utf8)
        #expect(call(#"{"names":["JustAdded"]}"#).contains("JustAdded.kt:1"))
        #expect(server.scanCount == 2)
    }
}
