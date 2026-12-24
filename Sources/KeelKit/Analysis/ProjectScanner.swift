import Foundation

/// Finds and reads an existing iOS project.
///
/// Everything is determined by reading files on disk — no `xcodebuild`, no
/// network, no AI. That means inspection also works on a project that does not
/// currently compile, which is often exactly when someone needs to understand
/// it.
public struct ProjectScanner {

    public enum ScanError: Error, CustomStringConvertible {
        case noProjectFound(path: String)
        case unreadableProject(String)
        /// Asked for Android where there is only an Xcode project.
        case noAndroidProject(path: String)

        public var description: String {
            switch self {
            case .noProjectFound(let path):
                return """
                    No .xcodeproj, .xcworkspace, settings.gradle or Package.swift found in \(path). \
                    Run this from a project directory, or pass a path.
                    """
            case .unreadableProject(let detail):
                return detail
            case .noAndroidProject(let path):
                return """
                    \(path) holds an iOS (Xcode) project or a Swift package, not an Android one: there is no \
                    settings.gradle here or in a folder directly inside it. iOS projects are \
                    read on macOS.
                    """
            }
        }
    }

    public let root: URL
    /// Which kind of project to read. Nil finds out: an Xcode project if there
    /// is one, otherwise a Gradle one. Given, it reads only that kind, for a
    /// folder holding both, as a monorepo with `ios/` and `android/` does.
    public let platform: Platform?

    public init(root: URL, platform: Platform? = nil) {
        self.root = root.standardizedFileURL
        self.platform = platform
    }

    // MARK: - Scan

    public func scan() throws -> ProjectModel {
        if platform == .android {
            guard let gradleRoot = GradleProject.find(from: root) else {
                let projects = try entries(withExtension: "xcodeproj")
                let workspaces = try entries(withExtension: "xcworkspace")
                let hasXcode = !projects.isEmpty || !workspaces.isEmpty || manifest(at: root) != nil
                throw hasXcode ? ScanError.noAndroidProject(path: root.path) : ScanError.noProjectFound(path: root.path)
            }
            return try scanAndroid(at: gradleRoot)
        }
        var model = try scanXcodeFirst()
        // Read as iOS without being asked to, beside an Android project: say
        // so, rather than leave the other half of the repository unmentioned.
        if platform == nil, model.platform == .iOS, GradleProject.find(from: root) != nil {
            model.alsoFound = .android
        }
        return model
    }

    private func scanXcodeFirst() throws -> ProjectModel {
        let workspaces = try entries(withExtension: "xcworkspace")
            // An .xcodeproj contains its own .xcworkspace; only a standalone
            // one means the project is opened through a workspace.
            .filter { $0.deletingLastPathComponent().pathExtension != "xcodeproj" }

        let projectPaths = try entries(withExtension: "xcodeproj")

        let containers = workspaces + projectPaths
        let hasProjectAtRoot = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
            .contains { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }
        let package = manifest(at: root)

        // A package at the root is the project, even with a demo app in a
        // folder below it: reading the demo would report a few of its files as
        // if they were the whole library.
        if let package, !hasProjectAtRoot, !packageSources(of: package).isEmpty {
            return try scanPackage(package, demoProjects: containers)
        }

        guard !containers.isEmpty else {
            // No Xcode project: an Android one, read from its Gradle files.
            if platform == nil, let gradleRoot = GradleProject.find(from: root) {
                return try scanAndroid(at: gradleRoot)
            }
            // Throws, saying why nothing in the package could be read.
            if let package { return try scanPackage(package, demoProjects: []) }
            throw ScanError.noProjectFound(path: root.path)
        }

        // Everything reported is scoped to the directory the project actually
        // lives in, which is not always the one Keel was invoked from.
        //
        // In a monorepo — ios/, backend/, web/ — running `keel inspect` at the
        // root would otherwise sweep a Swift backend into the app's source: its
        // files counted, its types fed to architecture detection, a
        // `ServerViewModel` read as a screen. The project file's own location
        // is the only thing that says where the app ends.
        let projectRoot = (workspaces.first ?? projectPaths.first)?
            .deletingLastPathComponent()
            .standardizedFileURL
            ?? root

        var projects: [XcodeProject] = []
        var packages: [PackageDependency] = []
        var packageProducts: Set<String> = []
        var configurations: [BuildConfiguration] = []

        // A project that cannot be read is skipped rather than fatal, so long as
        // something else could be. A leftover or half-written .xcodeproj sitting
        // beside a real one should not stop Keel reading the real one — and a
        // tool whose whole promise is working on broken projects cannot fall
        // over at the first broken thing it finds.
        var unreadable: [String] = []

        for path in projectPaths.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let file: XcodeProjectFile
            do {
                file = try Self.projectFile(at: path)
            } catch let error as PBXProjectFile.ParseError {
                unreadable.append(error.description)
                continue
            }

            projects.append(
                XcodeProject(
                    name: path.deletingPathExtension().lastPathComponent,
                    path: relativePath(of: path, from: projectRoot),
                    objectVersion: file.objectVersion,
                    usesSynchronizedFolders: file.usesSynchronizedFolders,
                    targets: file.targets()
                )
            )
            packages.append(contentsOf: file.packages())
            packageProducts.formUnion(file.packageProductNames())
            configurations += file.configurationNames().map {
                BuildConfiguration(name: $0, projectName: path.deletingPathExtension().lastPathComponent)
            }
        }

        // The same package can be referenced by several projects in a
        // workspace; report it once.
        var seen = Set<String>()
        let uniquePackages = packages.filter { seen.insert($0.url ?? $0.name).inserted }

        // Only when nothing at all could be read is there nothing to report.
        if projects.isEmpty, !unreadable.isEmpty {
            throw ScanError.unreadableProject(unreadable.joined(separator: "\n"))
        }

        let name = workspaces.first?.deletingPathExtension().lastPathComponent
            ?? projects.first?.name
            ?? root.lastPathComponent

        let sourceScanner = SourceScanner(root: projectRoot)

        // Structure comes from the directory layout: with synchronized folder
        // groups the project file says nothing about it at all.
        let layout = LayoutScanner(
            root: projectRoot,
            targetNames: ProjectModel.sourceTargetNames(from: projects.flatMap(\.targets))
        )

        let modules = layout.modules()
        let features = layout.features()
        // Parsed once, in two shapes: `parsed` still carries every raw
        // mention, which only the type graph needs, and `analysis` is what the
        // model itself will hold.
        let parsed = analyze(files: sourceScanner.swiftFiles(), relativeTo: projectRoot)
        let analysis = parsed.withoutReferences()
        let summary = sourceScanner.scan(analysis: analysis)

        // Built here rather than inside the model so the detector can read
        // them: architecture is now inferred from relationships, not only from
        // declarations, and the graphs are what carry those.
        let importGraph = ImportGraphBuilder(
            model: .init(
                rootPath: projectRoot.path,
                targets: projects.flatMap(\.targets),
                modules: modules,
                features: features,
                packages: uniquePackages,
                packageProducts: packageProducts,
                // Tests included here: "which files import XCTest" is a
                // real question, and the graph records ownership so a
                // caller can exclude them.
                analysis: analysis
            )
        ).build()

        let typeGraphBuilder = TypeGraphBuilder(
            inputs: .init(
                targets: projects.flatMap(\.targets),
                modules: modules,
                features: features,
                // Production code only, for the same reason architecture
                // detection reads production code only: a test double
                // imitates the real thing, and counting one would let the
                // test suite invent relationships the app does not have.
                analysis: parsed.excludingTests()
            )
        )
        let typeGraph = typeGraphBuilder.build()

        var model = ProjectModel(
            name: name,
            rootPath: projectRoot.path,
            workspacePath: workspaces.first.map { relativePath(of: $0, from: projectRoot) },
            projects: projects,
            schemes: schemes(in: projectPaths + workspaces),
            dependencies: uniquePackages.sorted { $0.name.lowercased() < $1.name.lowercased() },
            configurations: configurations,
            modules: modules,
            features: features,
            source: summary,
            analysis: analysis,
            importGraph: importGraph,
            typeGraph: typeGraph,
            architecture: ArchitectureDetector(
                modules: modules,
                features: features,
                // Detection reads production code only. A test double imitates
                // the real thing on purpose, and counting one would let the
                // test suite change the architecture Keel reports.
                analysis: analysis.excludingTests(),
                typeGraph: typeGraph,
                dependencies: DependencyGraphBuilder(inputs: .init(
                    importGraph: importGraph, typeGraph: typeGraph, modules: modules
                )).build()
            ).detect()
        )

        // Whatever Package.swift was not read is named, so the report is not
        // taken for an account of the package.
        if package != nil, !hasProjectAtRoot {
            model.unread = "Package.swift found but not read: Keel found no Swift files for its targets, "
                + "so only the Xcode project was analysed."
        } else if package != nil {
            model.unread = "Package.swift beside the Xcode project is not read as a package: "
                + "the targets listed are the Xcode project's."
        } else if packageAbove(projectRoot) {
            model.unread = "A Package.swift in a folder above was not read: only this Xcode project was analysed."
        }
        model.testReferences = typeGraphBuilder.testReferences(from: parsed)
        return model
    }

    /// `project.pbxproj` where there is one, otherwise the newer
    /// `project.xcproj`.
    private static func projectFile(at path: URL) throws -> XcodeProjectFile {
        func holds(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: path.appendingPathComponent(name).path)
        }
        if !holds("project.pbxproj"), holds("project.xcproj") {
            return try XCProjFile(path: path)
        }
        return try PBXProjectFile(path: path)
    }

    // MARK: - Source

    /// Parses every Swift file the source scanner found.
    ///
    /// Files are parsed in parallel: a few hundred files is normal and each
    /// parse is independent, so this is the one place concurrency is worth the
    /// complexity.
    func analyze(files: [URL], relativeTo root: URL) -> SourceAnalysis {
        let analyzer = SwiftSourceAnalyzer()

        var results = [FileAnalysis?](repeating: nil, count: files.count)
        results.withUnsafeMutableBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return }

            // The compiler cannot see that these writes are disjoint, and it is
            // right not to assume it. The guarantee is the loop's: iteration
            // `index` writes slot `index` and nothing else, every slot is
            // written at most once, and nothing reads until concurrentPerform
            // has returned.
            nonisolated(unsafe) let base = baseAddress

            DispatchQueue.concurrentPerform(iterations: files.count) { index in
                // Each iteration writes to its own slot, so no two threads
                // touch the same memory.
                (base + index).pointee = analyzer.analyze(
                    fileAt: files[index], relativeTo: root
                )
            }
        }

        return SourceAnalysis(files: results.compactMap { $0 })
    }

    // MARK: - Schemes

    /// Shared schemes live in the container; user schemes live under
    /// `xcuserdata` and are usually gitignored.
    private func schemes(in containers: [URL]) -> [Scheme] {
        var found: [Scheme] = []

        for container in containers {
            let shared = container
                .appendingPathComponent("xcshareddata")
                .appendingPathComponent("xcschemes")
            found += schemeNames(in: shared).map { Scheme(name: $0, isShared: true) }

            let userData = container.appendingPathComponent("xcuserdata")
            for directory in (try? FileManager.default.contentsOfDirectory(
                at: userData,
                includingPropertiesForKeys: nil
            )) ?? [] {
                let userSchemes = directory.appendingPathComponent("xcschemes")
                found += schemeNames(in: userSchemes).map { Scheme(name: $0, isShared: false) }
            }
        }

        // A scheme shared in one place and user-local in another counts as
        // shared, which is what determines whether CI can see it.
        var byName: [String: Scheme] = [:]
        for scheme in found {
            if let existing = byName[scheme.name], existing.isShared { continue }
            byName[scheme.name] = scheme
        }
        return byName.values.sorted { $0.name < $1.name }
    }

    private func schemeNames(in directory: URL) -> [String] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
        return contents
            .filter { $0.pathExtension == "xcscheme" }
            .map { $0.deletingPathExtension().lastPathComponent }
    }

    // MARK: - Helpers

    /// Finds containers at the root, then one level down.
    ///
    /// A deep search would wander into Pods and checked-out packages, each of
    /// which brings its own projects and would drown the real one.
    private func entries(withExtension pathExtension: String) throws -> [URL] {
        let fileManager = FileManager.default
        var results: [URL] = []

        func collect(in directory: URL) {
            let contents = (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            results += contents.filter { $0.pathExtension == pathExtension }
        }

        collect(in: root)
        if results.isEmpty {
            let subdirectories = (try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for directory in subdirectories
            where (try? directory.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                collect(in: directory)
            }
        }

        return results
    }

    func relativePath(of url: URL, from base: URL) -> String {
        let path = url.standardizedFileURL.path
        let prefix = base.path + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }
}
