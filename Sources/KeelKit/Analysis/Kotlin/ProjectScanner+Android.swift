import Foundation

extension ProjectScanner {

    /// Reads an Android project into the same model an Xcode project produces.
    ///
    /// Gradle modules become targets, with their tests as test targets beside
    /// them. Inside the main application module, the folders under its package
    /// root are the modules and `feature/…` folders the features, exactly as an
    /// iOS app's top-level groups are; every other Gradle module is a module of
    /// its own, and a `:feature:x` module a feature.
    func scanAndroid(at gradleRoot: URL) throws -> ProjectModel {
        let gradle = GradleProject(root: gradleRoot)
        guard !gradle.modules.isEmpty else {
            throw ScanError.unreadableProject(
                "Found \(gradleRoot.path)/settings.gradle, but none of the modules it includes has a build file."
            )
        }

        var targets: [Target] = []
        for module in gradle.modules {
            targets.append(Target(
                name: module.path,
                productType: module.kind == .application ? .application : module.kind == .library ? .framework : .other,
                bundleIdentifier: module.applicationID,
                deploymentTarget: module.minimumSDK,
                swiftVersion: nil,
                platform: "Android",
                strictConcurrency: nil
            ))
            for (set, type) in [("test", ProductType.unitTestBundle), ("androidTest", .uiTestBundle)] {
                let directory = gradleRoot.appendingPathComponent(module.path).appendingPathComponent("src/\(set)")
                if FileManager.default.fileExists(atPath: directory.path) {
                    targets.append(Target(
                        name: "\(module.path)/src/\(set)", productType: type, bundleIdentifier: nil,
                        deploymentTarget: nil, swiftVersion: nil, platform: "Android", strictConcurrency: nil
                    ))
                }
            }
        }

        // The application with the most code is the app whose layout is read;
        // a second application module is a module beside it.
        let applications = gradle.modules.filter { $0.kind == .application }
        let main = applications.max { GradleProject.kotlinCount(in: gradleRoot.appendingPathComponent($0.path))
            < GradleProject.kotlinCount(in: gradleRoot.appendingPathComponent($1.path)) } ?? gradle.modules[0]

        let layout = LayoutScanner(
            root: gradleRoot, targetNames: [], platform: .android, sourceRoot: gradle.packageRoot(of: main)
        )
        var modules = layout.modules()
        var features = layout.features()
        if features.isEmpty {
            features = Self.packageFeatures(from: modules, root: gradleRoot)
        }
        for module in gradle.modules where module != main {
            let components = module.path.split(separator: "/").map(String.init)
            let count = GradleProject.kotlinCount(in: gradleRoot.appendingPathComponent(module.path))
            if components.count >= 2, ["feature", "features"].contains(components[components.count - 2].lowercased()) {
                features.append(Feature(name: components.last!, path: module.path, layers: [], swiftFileCount: count))
            } else {
                modules.append(Module(
                    name: module.path.replacingOccurrences(of: "/", with: ":"),
                    path: module.path,
                    swiftFileCount: count,
                    role: Module.Role(directoryName: components.last ?? module.path)
                ))
            }
        }
        modules.sort { $0.name < $1.name }
        features.sort { $0.name < $1.name }

        let sourceScanner = SourceScanner(root: gradleRoot, platform: .android)
        let summary = sourceScanner.scan()
        let parsed = analyzeKotlin(files: sourceScanner.sourceFiles(), relativeTo: gradleRoot)
        let analysis = parsed.withoutReferences()

        let importGraph = ImportGraphBuilder(
            model: .init(
                rootPath: gradleRoot.path,
                targets: targets,
                modules: modules,
                features: features,
                packages: gradle.libraries,
                packageProducts: [],
                analysis: analysis
            )
        ).build()

        let typeGraphBuilder = TypeGraphBuilder(
            inputs: .init(
                targets: targets, modules: modules, features: features,
                analysis: parsed.excludingTests(),
                platform: .android
            )
        )
        let typeGraph = typeGraphBuilder.build()

        var model = ProjectModel(
            name: gradle.name,
            rootPath: gradleRoot.path,
            workspacePath: nil,
            projects: [XcodeProject(
                name: gradle.name, path: "settings.gradle", objectVersion: 0,
                usesSynchronizedFolders: false, targets: targets
            )],
            schemes: [],
            dependencies: gradle.libraries,
            configurations: [],
            modules: modules,
            features: features,
            source: summary,
            analysis: analysis,
            importGraph: importGraph,
            typeGraph: typeGraph,
            architecture: ArchitectureDetector(
                modules: modules,
                features: features,
                analysis: analysis.excludingTests(),
                typeGraph: typeGraph,
                dependencies: DependencyGraphBuilder(inputs: .init(
                    importGraph: importGraph, typeGraph: typeGraph, modules: modules
                )).build(),
                platform: .android,
                source: summary
            ).detect()
        )
        model.platform = .android
        model.keepRuleRisks = KeepRules.risks(at: gradleRoot, modules: gradle.modules.map(\.path))
        model.testReferences = typeGraphBuilder.testReferences(from: parsed)
        return model
    }

    /// Folders that are shared code by name, never a feature.
    static let sharedPackageNames: Set<String> = [
        "core", "common", "shared", "base", "di", "navigation", "nav", "ui", "theme", "designsystem",
        "components", "util", "utils", "extensions", "ext", "model", "models", "domain", "data",
        "network", "api", "remote", "local", "database", "db", "app", "config", "startup", "catalog",
    ]

    /// Package by feature, without a `feature/` folder: `home`, `auth` and
    /// `login` side by side with `core` and `navigation` at the top of the
    /// package. Common enough on Android that leaving it out would report no
    /// features in a project made of them. The basis is the folder name, as it
    /// is for a `Features/` folder on iOS, and the shared names above are kept
    /// out.
    static func packageFeatures(from modules: [Module], root: URL) -> [Feature] {
        modules
            .filter { $0.role == .other && !sharedPackageNames.contains($0.name.lowercased()) && !$0.name.contains(":") }
            .map { module in
                let directory = root.appendingPathComponent(module.path)
                let layers = ((try? FileManager.default.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
                )) ?? [])
                    .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
                    .map(\.lastPathComponent)
                    .sorted()
                return Feature(name: module.name, path: module.path, layers: layers, swiftFileCount: module.swiftFileCount)
            }
    }

    /// Kotlin files parsed in parallel, as Swift files are.
    private func analyzeKotlin(files: [URL], relativeTo root: URL) -> SourceAnalysis {
        let analyzer = KotlinSourceAnalyzer()
        var results = [FileAnalysis?](repeating: nil, count: files.count)
        results.withUnsafeMutableBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            // Each iteration writes its own slot and nothing reads until
            // concurrentPerform returns; the same guarantee as the Swift path.
            nonisolated(unsafe) let base = baseAddress
            DispatchQueue.concurrentPerform(iterations: files.count) { index in
                (base + index).pointee = analyzer.analyze(fileAt: files[index], relativeTo: root)
            }
        }
        return SourceAnalysis(files: results.compactMap { $0 })
    }
}
