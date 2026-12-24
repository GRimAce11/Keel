import Foundation

/// Reading a Swift package: each target in the manifest is a module, and only
/// the files in the targets' folders are read, so a demo app or an example
/// beside them is never counted as the library.
extension ProjectScanner {

    /// The manifest at the root, when there is one.
    func manifest(at directory: URL) -> PackageManifest? {
        let file = directory.appendingPathComponent("Package.swift")
        guard let source = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return PackageManifest(source: source)
    }

    /// The targets whose folders hold Swift. Empty means there is nothing to
    /// read the package from.
    ///
    /// - Parameter skipping: folders inside a target that are something else,
    ///   such as a demo app under a target whose path is the root.
    func packageSources(
        of manifest: PackageManifest, skipping: [URL] = []
    ) -> [(target: PackageManifest.Target, path: String, files: [URL])] {
        let sources = manifest.targets.filter(\.kind.hasSources)
        let single = sources.filter { $0.kind != .testTarget }.count == 1

        return sources.compactMap { target -> (target: PackageManifest.Target, path: String, files: [URL])? in
            guard let path = directory(of: target, isOnlySourceTarget: single) else { return nil }
            let base = path.isEmpty ? root : root.appendingPathComponent(path)
            let included = target.sources.map { base.appendingPathComponent($0).standardizedFileURL.path }
            let excluded = target.exclude.map { base.appendingPathComponent($0).standardizedFileURL.path }
                + skipping.map(\.standardizedFileURL.path)

            let files = SourceScanner(root: base).sourceFiles().filter { file in
                let filePath = file.standardizedFileURL.path
                func isWithin(_ entry: String) -> Bool { filePath == entry || filePath.hasPrefix(entry + "/") }
                return (included.isEmpty || included.contains(where: isWithin))
                    && !excluded.contains(where: isWithin)
                    && file.lastPathComponent != "Package.swift"
            }
            return files.isEmpty ? nil : (target, path, files)
        }
    }

    /// SwiftPM's own search: the `path:` given, or the target's name under one
    /// of the predefined folders.
    private func directory(of target: PackageManifest.Target, isOnlySourceTarget: Bool) -> String? {
        if let path = target.path {
            let trimmed = path.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
            return trimmed
        }
        var parents = ["Sources", "Source", "src", "srcs"]
        if target.kind == .testTarget { parents.insert("Tests", at: 0) }
        if target.kind == .plugin { parents = ["Plugins"] }

        for parent in parents {
            let candidate = "\(parent)/\(target.name)"
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(
                atPath: root.appendingPathComponent(candidate).path, isDirectory: &isDirectory
            ), isDirectory.boolValue {
                return candidate
            }
        }
        // A package with one target may keep its files straight in `Sources`.
        if isOnlySourceTarget, target.kind != .testTarget,
           FileManager.default.fileExists(atPath: root.appendingPathComponent("Sources").path) {
            return "Sources"
        }
        return nil
    }

    func scanPackage(_ manifest: PackageManifest, demoProjects: [URL]) throws -> ProjectModel {
        let found = packageSources(of: manifest, skipping: demoProjects.map { $0.deletingLastPathComponent() })
        guard !found.isEmpty else {
            throw ScanError.unreadableProject(
                "Package.swift in \(root.path) declares no target Keel could find Swift files for. "
                    + "Targets built up in code cannot be read without running the manifest."
            )
        }

        let name = manifest.name ?? root.lastPathComponent
        // An Xcode target names one platform. iOS stands for a package that
        // declares several; `declaredPlatforms` keeps the whole list.
        let primary = manifest.platforms.first { $0.sdk == "iphoneos" } ?? manifest.platforms.first

        let targets = found.map { entry -> Target in
            var target = Target(
                name: entry.target.name,
                productType: Self.productType(of: entry.target.kind),
                bundleIdentifier: nil,
                deploymentTarget: primary?.version,
                swiftVersion: entry.target.languageMode ?? manifest.swiftVersion,
                platform: primary?.sdk,
                strictConcurrency: nil
            )
            target.sourcePath = entry.path
            return target
        }

        let modules = found
            .filter { $0.target.kind != .testTarget && $0.target.kind != .plugin }
            .map { entry in
                Module(
                    name: entry.target.name,
                    path: entry.path,
                    swiftFileCount: entry.files.count,
                    role: Module.Role(directoryName: entry.target.name)
                )
            }
            .sorted { $0.name < $1.name }

        let features = found
            .filter { $0.target.kind != .testTarget }
            .flatMap { entry -> [Feature] in
                var layout = LayoutScanner(root: root, targetNames: [])
                layout.sourceRoot = root.appendingPathComponent(entry.path)
                return layout.features()
            }
            .sorted { $0.name < $1.name }

        // Targets may share a folder and split it with `sources:`.
        var seen = Set<String>()
        let files = found.flatMap(\.files)
            .filter { seen.insert($0.standardizedFileURL.path).inserted }
            .sorted { $0.path < $1.path }

        let testPaths = found.filter { $0.target.kind == .testTarget }.map { $0.path + "/" }
        let parsed = analyze(files: files, relativeTo: root)
        let analysis = parsed.withoutReferences()
        // A test target need not be called `…Tests`, so it is left out by the
        // folder the manifest gives it as well as by name.
        func production(_ source: SourceAnalysis) -> SourceAnalysis {
            SourceAnalysis(files: source.excludingTests().files.filter { file in
                !testPaths.contains { file.path.hasPrefix($0) }
            })
        }

        let importGraph = ImportGraphBuilder(
            model: .init(
                rootPath: root.path,
                targets: targets,
                modules: modules,
                features: features,
                packages: manifest.dependencies,
                packageProducts: manifest.products,
                analysis: analysis
            )
        ).build()

        let typeGraphBuilder = TypeGraphBuilder(
            inputs: .init(targets: targets, modules: modules, features: features, analysis: production(parsed))
        )
        let typeGraph = typeGraphBuilder.build()

        var model = ProjectModel(
            name: name,
            rootPath: root.path,
            workspacePath: nil,
            projects: [
                XcodeProject(
                    name: name,
                    path: "Package.swift",
                    objectVersion: 0,
                    usesSynchronizedFolders: true,
                    targets: targets
                )
            ],
            schemes: [],
            dependencies: manifest.dependencies.sorted { $0.name.lowercased() < $1.name.lowercased() },
            configurations: [],
            modules: modules,
            features: features,
            source: SourceScanner(root: root).scan(files, analysis: analysis),
            analysis: analysis,
            importGraph: importGraph,
            typeGraph: typeGraph,
            architecture: ArchitectureDetector(
                modules: modules,
                features: features,
                analysis: production(analysis),
                typeGraph: typeGraph,
                dependencies: DependencyGraphBuilder(inputs: .init(
                    importGraph: importGraph, typeGraph: typeGraph, modules: modules
                )).build()
            ).detect()
        )

        if !manifest.platforms.isEmpty {
            model.declaredPlatforms = manifest.platforms.map { Platform.displayName(forSDK: $0.sdk) }.sorted()
        }

        var notes: [String] = []
        if manifest.isIncomplete {
            notes.append("Package.swift puts some targets together in code; only those written out are listed.")
        }
        if !demoProjects.isEmpty {
            let paths = demoProjects.map { relativePath(of: $0, from: root) }.sorted()
            notes.append(
                "Read from Package.swift. Not read: \(Prose.list(paths)). Pass its folder to read it."
            )
        }
        model.unread = notes.isEmpty ? nil : notes.joined(separator: " ")
        model.testReferences = typeGraphBuilder.testReferences(from: parsed)
        return model
    }

    /// A `Package.swift` in a folder above, up to the repository's root, so
    /// that reading a demo app inside a package says the package was not read.
    func packageAbove(_ directory: URL) -> Bool {
        var current = directory.standardizedFileURL
        for _ in 0..<4 {
            guard current.path != "/",
                  !FileManager.default.fileExists(atPath: current.appendingPathComponent(".git").path)
            else { return false }
            current = current.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: current.appendingPathComponent("Package.swift").path) {
                return true
            }
        }
        return false
    }

    private static func productType(of kind: PackageManifest.Target.Kind) -> ProductType {
        switch kind {
        case .target: return .library
        case .executableTarget: return .executable
        case .testTarget: return .unitTestBundle
        case .macro, .plugin, .systemLibrary, .binaryTarget: return .other
        }
    }
}
