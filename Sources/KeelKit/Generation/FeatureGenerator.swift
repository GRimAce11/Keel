import Foundation

/// Adds one feature to a project that already exists.
///
/// The project decides the shape, not Keel. Where features live, which layers
/// they are divided into, and which infrastructure exists are all read from the
/// project before anything is written — a project generated without networking
/// gets a feature with no networking in it, rather than a compile error and a
/// stack it never asked for.
public struct FeatureGenerator {

    public enum GenerationError: Error, CustomStringConvertible {
        case invalidName(String)
        case alreadyExists(path: String)
        case noSourceDirectory
        case templatesMissing
        case noCompose
        case writeFailed(path: String, underlying: Error)

        public var description: String {
            switch self {
            case .invalidName(let reason):
                return reason
            case .alreadyExists(let path):
                return "\(path) already exists. Delete it, or choose another name."
            case .noSourceDirectory:
                return """
                    Keel could not find the app's source directory, so it does not \
                    know where features belong in this project.
                    """
            case .noCompose:
                return """
                    No Jetpack Compose Material 3 found in this project. Keel \
                    generates Compose screens, so it would not compile here.
                    """
            case .templatesMissing:
                return "Bundled feature templates could not be located. Please open an issue."
            case .writeFailed(let path, let underlying):
                return "Could not write \(path): \(underlying.localizedDescription)"
            }
        }
    }

    public struct Outcome: Sendable, Equatable {
        public let name: String
        /// Relative to the project root.
        public let featurePath: String
        public let writtenFiles: [String]
        /// True when the project picks new files up on its own.
        public let usesSynchronizedFolders: Bool
    }

    public let model: ProjectModel
    public let console: Console

    public init(model: ProjectModel, console: Console = .shared) {
        self.model = model
        self.console = console
    }

    // MARK: - Generate

    public func generate(named rawName: String) throws -> Outcome {
        let name = try validated(rawName)
        if model.platform == .android { return try generateAndroid(named: name) }
        let root = URL(fileURLWithPath: model.rootPath)

        guard let featuresDirectory = featuresDirectoryPath() else {
            throw GenerationError.noSourceDirectory
        }

        let featurePath = "\(featuresDirectory)/\(name)"
        if FileManager.default.fileExists(atPath: root.appendingPathComponent(featurePath).path) {
            throw GenerationError.alreadyExists(path: featurePath)
        }

        guard let templates = try? TemplateCatalog().featureDirectory() else {
            throw GenerationError.templatesMissing
        }

        let renderer = TemplateRenderer(
            configuration: try inferredConfiguration(),
            extraTokens: [
                "__FEATURE_NAME__": name,
                "__FEATURES_DIR__": featuresDirectory,
            ]
        )

        let written = try render(tree: templates, into: root, with: renderer)

        return Outcome(
            name: name,
            featurePath: featurePath,
            writtenFiles: written.sorted(),
            usesSynchronizedFolders: model.projects.allSatisfy(\.usesSynchronizedFolders)
        )
    }

    // MARK: - Android

    private func generateAndroid(named name: String) throws -> Outcome {
        let segment = name.lowercased()
        guard segment.allSatisfy(\.isASCII), !ProjectName.isReservedPackageSegment(segment) else {
            throw GenerationError.invalidName("`\(name)` cannot name a package. Choose another name.")
        }

        let analysis = model.analysis.excludingTests()
        func uses(_ library: String) -> Bool {
            model.dependencies.contains { $0.name == library }
        }
        guard uses("androidx.compose.material3:material3")
            || analysis.files.contains(where: { file in
                file.imports.contains { $0.module.hasPrefix("androidx.compose.material3") }
            })
        else { throw GenerationError.noCompose }

        let root = URL(fileURLWithPath: model.rootPath)
        guard let featuresDirectory = androidFeaturesDirectory(),
              let featuresPackage = Self.packageName(of: featuresDirectory)
        else { throw GenerationError.noSourceDirectory }

        let featurePath = "\(featuresDirectory)/\(segment)"
        if FileManager.default.fileExists(atPath: root.appendingPathComponent(featurePath).path) {
            throw GenerationError.alreadyExists(path: featurePath)
        }

        guard let templates = try? TemplateCatalog(platform: .android).featureDirectory() else {
            throw GenerationError.templatesMissing
        }

        // The project's own `ApiClient`, wherever it lives.
        let apiPackage = analysis.declaredTypes
            .first { $0.name == "ApiClient" }
            .flatMap { Self.packageName(of: ($0.path as NSString).deletingLastPathComponent) }

        var components: Set<Component> = []
        if apiPackage != nil { components.insert(.networking) }
        if uses("junit:junit") { components.insert(.testing) }

        let renderer = TemplateRenderer(
            configuration: ProjectConfiguration(
                name: try ProjectName(name),
                components: components,
                platform: .android
            ),
            extraTokens: [
                "__FEATURE_NAME__": name,
                "__FEATURE_DIR__": featurePath,
                "__TEST_DIR__": featurePath.replacingOccurrences(of: "src/main/", with: "src/test/"),
                "__FEATURE_PACKAGE__": "\(featuresPackage).\(segment)",
                "__API_PACKAGE__": apiPackage ?? "",
            ],
            flags: uses("androidx.lifecycle:lifecycle-runtime-compose") ? ["lifecycleCompose"] : []
        )

        let written = try render(tree: templates, into: root, with: renderer)

        return Outcome(
            name: name,
            featurePath: featurePath,
            writtenFiles: written.sorted(),
            usesSynchronizedFolders: true
        )
    }

    /// The app module's feature container: the one it has, else the package
    /// root where features already sit beside each other, else `features`
    /// under the package root. A `:feature:x` Gradle module is not a
    /// container, since adding one means editing the build.
    func androidFeaturesDirectory() -> String? {
        let root = URL(fileURLWithPath: model.rootPath)
        let gradle = GradleProject(root: root)
        let applications = gradle.modules.filter { $0.kind == .application }
        guard let main = applications.max(by: {
            GradleProject.kotlinCount(in: root.appendingPathComponent($0.path))
                < GradleProject.kotlinCount(in: root.appendingPathComponent($1.path))
        }), let source = gradle.packageRoot(of: main) else { return nil }

        let packageRoot = FilePath.relative(of: source, from: root)
        let inPackage = { (path: String) in path.hasPrefix(packageRoot + "/") }

        // Where features already are, whatever the folder is called.
        if let feature = model.features.first(where: { inPackage($0.path) }) {
            return (feature.path as NSString).deletingLastPathComponent
        }
        let container = model.modules.first { $0.role == .features && inPackage($0.path) }
        return container?.path ?? "\(packageRoot)/features"
    }

    /// `app/src/main/java/com/acme/shop` -> `com.acme.shop`.
    static func packageName(of directory: String) -> String? {
        for marker in ["src/main/java/", "src/main/kotlin/"] {
            if let range = directory.range(of: marker) {
                return directory[range.upperBound...].replacingOccurrences(of: "/", with: ".")
            }
        }
        return nil
    }

    // MARK: - Reading the project

    /// A feature name has to be usable as a Swift type name, because it becomes
    /// one in five different files.
    private func validated(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !name.isEmpty else {
            throw GenerationError.invalidName("A feature needs a name.")
        }
        guard name.allSatisfy({ $0.isLetter || $0.isNumber }) else {
            throw GenerationError.invalidName(
                "`\(name)` is not usable as a type name. Letters and digits only."
            )
        }
        guard let first = name.first, first.isLetter else {
            throw GenerationError.invalidName("`\(name)` must start with a letter.")
        }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// Where this project keeps its features, relative to the root.
    ///
    /// An existing feature container is reused whatever it is called, since the
    /// project already decided. Only a project with none gets Keel's default,
    /// and even then it goes inside the app's own source directory rather than
    /// somewhere Keel picked.
    func featuresDirectoryPath() -> String? {
        if let container = model.modules.first(where: { $0.role == .features }) {
            return container.path
        }

        let layout = LayoutScanner(
            root: URL(fileURLWithPath: model.rootPath),
            targetNames: model.sourceTargetNames
        )
        guard let source = layout.sourceDirectory() else { return nil }

        let relative = FilePath.relative(of: source, from: URL(fileURLWithPath: model.rootPath))
        return "\(relative)/Features"
    }

    /// What the project already has, so the feature is built from the same
    /// parts rather than introducing new ones.
    ///
    /// Read from declarations rather than assumed: a project without an
    /// `APIClientProtocol` has no networking layer to depend on, whatever its
    /// folder names suggest.
    func inferredConfiguration() throws -> ProjectConfiguration {
        var components: Set<Component> = []
        let analysis = model.analysis.excludingTests()
        let names = Set(analysis.declaredTypes.map(\.name))

        if names.contains("APIClientProtocol") || names.contains("APIClient") {
            components.insert(.networking)
        }
        if names.contains(where: { $0.hasSuffix("Container") }) {
            components.insert(.dependencyInjection)
        }
        if !model.testTargets.isEmpty {
            components.insert(.testing)
        }

        return ProjectConfiguration(
            name: try ProjectName(model.name),
            bundleIdentifierPrefix: model.appTargets.compactMap(\.bundleIdentifier).first
                ?? "com.example",
            components: components
        )
    }

    // MARK: - Writing

    private func render(
        tree source: URL,
        into destination: URL,
        with renderer: TemplateRenderer
    ) throws -> [String] {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: source,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var written: [String] = []

        for case let fileURL as URL in enumerator {
            let isDirectory = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDirectory { continue }

            let relativePath = fileURL.path
                .replacingOccurrences(of: source.path + "/", with: "")
                .split(separator: "/")
                .map { renderer.renderPath(String($0)) }
                .joined(separator: "/")

            let target = destination.appendingPathComponent(relativePath)

            do {
                let data = try Data(contentsOf: fileURL)
                let output = renderer.renderContents(of: data) ?? data

                // A file whose whole body sat inside a disabled conditional
                // renders to nothing — the test file for a project with no test
                // target, say.
                if renderer.isEffectivelyEmpty(output) { continue }

                // Never overwrite. Adding a feature must not silently replace
                // something already there.
                guard !fileManager.fileExists(atPath: target.path) else { continue }

                try fileManager.createDirectory(
                    at: target.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try output.write(to: target)
                written.append(relativePath)
            } catch {
                throw GenerationError.writeFailed(path: relativePath, underlying: error)
            }
        }

        return written
    }
}
