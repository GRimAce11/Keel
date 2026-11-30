import Foundation

/// What a Gradle build says about an Android project, read from its files.
///
/// No Gradle is run. A build script is a program, and running one to read it
/// would mean a JVM, a network and the project's own plugins: everything Keel
/// promises not to need, on exactly the projects that do not currently build.
/// So the scripts are read as text, for the handful of facts that are almost
/// always written literally: which modules exist, what kind each is, its
/// application id and minimum SDK, which modules it depends on, and which
/// libraries. A fact computed at build time is reported as absent, not
/// guessed.
struct GradleProject {

    struct Module: Equatable {
        enum Kind: Equatable { case application, library, other }

        /// `app`, `core/designsystem`: the directory, relative to the build root.
        let path: String
        let kind: Kind
        let applicationID: String?
        let minimumSDK: String?
        /// Directories of the modules this one depends on.
        let projectDependencies: [String]
        /// Library aliases and coordinates its build file names.
        let libraryReferences: [String]
    }

    let root: URL
    let name: String
    let modules: [Module]
    let libraries: [PackageDependency]

    // MARK: - Finding

    /// The directory holding `settings.gradle(.kts)`: the given one, or one
    /// directly inside it, as `android/` sits beside `ios/` in a monorepo.
    static func find(from root: URL) -> URL? {
        func hasSettings(_ directory: URL) -> Bool {
            ["settings.gradle.kts", "settings.gradle"].contains {
                FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
            }
        }
        if hasSettings(root) { return root }
        let children = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return children
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .first(where: hasSettings)
    }

    // MARK: - Reading

    init(root: URL) {
        self.root = root
        let settings = Self.read(root, "settings.gradle.kts") ?? Self.read(root, "settings.gradle") ?? ""
        let catalog = VersionCatalog(text: Self.read(root.appendingPathComponent("gradle"), "libs.versions.toml") ?? "")

        name = Self.firstMatch(#"rootProject\.name\s*=\s*["']([^"']+)["']"#, in: settings) ?? root.lastPathComponent

        let included = Self.includedModules(in: settings)
        modules = included.compactMap { gradlePath -> Module? in
            let path = gradlePath.split(separator: ":").joined(separator: "/")
            let directory = root.appendingPathComponent(path)
            guard let build = Self.read(directory, "build.gradle.kts") ?? Self.read(directory, "build.gradle") else {
                return nil
            }
            return Module(
                path: path,
                kind: Self.kind(of: build),
                applicationID: Self.firstMatch(#"applicationId\s*=?\s*["']([^"']+)["']"#, in: build),
                minimumSDK: Self.firstMatch(#"minSdk(?:Version)?\s*=?\s*\(?\s*(\d+)"#, in: build)
                    ?? Self.firstMatch(#"minSdk(?:Version)?\s*=\s*libs\.versions\.([A-Za-z0-9_.\-]+?)\.get\("#, in: build)
                        .flatMap { catalog.version(named: $0) },
                projectDependencies: Self.matches(#"project\(\s*(?:path\s*=\s*)?["']:?([^"']+)["']\s*\)"#, in: build)
                    .map { $0.split(separator: ":").joined(separator: "/") },
                libraryReferences: Self.matches(#"\blibs\.((?!plugins\.|versions\.|bundles\.)[A-Za-z0-9_.]+)"#, in: build)
                    + Self.matches(#"(?:implementation|api|ksp|kapt)\s*\(?\s*["']([^"':]+:[^"':]+)(?::[^"']*)?["']"#, in: build)
            )
        }

        // Only libraries a module actually names. A catalog commonly lists
        // more than the build uses, and an unused entry is not a dependency.
        var seen = Set<String>()
        var libraries: [PackageDependency] = []
        for reference in modules.flatMap(\.libraryReferences) {
            let library = reference.contains(":")
                ? PackageDependency(name: reference, url: nil, requirement: nil, isLocal: false)
                : catalog.library(alias: reference)
            guard let library, seen.insert(library.name).inserted else { continue }
            libraries.append(library)
        }
        self.libraries = libraries.sorted { $0.name < $1.name }
    }

    /// `include(":app", ":core:designsystem")` and Groovy's `include ':app'`,
    /// one call or several. `includeBuild` and the repository filters that
    /// also start with `include` are not modules.
    static func includedModules(in settings: String) -> [String] {
        var found: [String] = []
        let pattern = #"(?m)^\s*include\s*(\(([^)]*)\)|([^\n]*))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(settings.startIndex..., in: settings)
        for match in regex.matches(in: settings, range: range) {
            for group in [2, 3] {
                guard let groupRange = Range(match.range(at: group), in: settings) else { continue }
                found += matches(#"["'](:[^"']+)["']"#, in: String(settings[groupRange]))
            }
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0).inserted }
    }

    static func kind(of build: String) -> Module.Kind {
        if build.contains("com.android.application") || build.contains("android.application") {
            return .application
        }
        if build.contains("com.android.library") || build.contains("android.library")
            || build.contains("kotlin(\"jvm\")") || build.contains("kotlin.jvm") || build.contains("java-library") {
            return .library
        }
        return .other
    }

    // MARK: - Source

    /// Where a module's own source starts: past `src/main/java` (or
    /// `kotlin`) and down the package path, `com/acme/app`, to the first
    /// directory that holds more than one thing or any Kotlin.
    func packageRoot(of module: Module) -> URL? {
        let fileManager = FileManager.default
        let base = root.appendingPathComponent(module.path).appendingPathComponent("src/main")
        let candidates = ["java", "kotlin"].map { base.appendingPathComponent($0) }
            .filter { fileManager.fileExists(atPath: $0.path) }
        guard var directory = candidates.max(by: { Self.kotlinCount(in: $0) < Self.kotlinCount(in: $1) }) else {
            return nil
        }
        while true {
            let contents = (try? fileManager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            )) ?? []
            let directories = contents.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            guard directories.count == 1, contents.count == 1 else { return directory }
            directory = directories[0]
        }
    }

    static func kotlinCount(in directory: URL) -> Int {
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return 0 }
        var count = 0
        for case let url as URL in enumerator where url.pathExtension == "kt" { count += 1 }
        return count
    }

    // MARK: - Helpers

    static func read(_ directory: URL, _ name: String) -> String? {
        try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    }

    static func firstMatch(_ pattern: String, in text: String) -> String? {
        matches(pattern, in: text).first
    }

    /// The first capture group of every match.
    static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }
}

// MARK: - Version catalog

/// `gradle/libs.versions.toml`, read for its `[versions]` and `[libraries]`.
///
/// Gradle turns an alias's dashes and underscores into dots for `libs.…`, so
/// lookups compare aliases with all three treated alike.
struct VersionCatalog {
    private var versions: [String: String] = [:]
    private var libraries: [String: PackageDependency] = [:]

    init(text: String) {
        var section = ""
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") || line.isEmpty { continue }
            if line.hasPrefix("[") { section = line; continue }
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = Self.normalised(line[..<equals].trimmingCharacters(in: .whitespaces))
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)

            switch section {
            case "[versions]":
                versions[key] = Self.unquoted(value)
            case "[libraries]":
                libraries[key] = library(from: value)
            default:
                break
            }
        }
        // Version references resolved once every version is known.
        for (key, library) in libraries {
            guard let requirement = library.requirement, requirement.hasPrefix("ref:") else { continue }
            libraries[key] = PackageDependency(
                name: library.name, url: nil,
                requirement: versions[Self.normalised(String(requirement.dropFirst(4)))],
                isLocal: false
            )
        }
    }

    func version(named name: String) -> String? { versions[Self.normalised(name)] }

    func library(alias: String) -> PackageDependency? { libraries[Self.normalised(alias)] }

    /// `{ module = "g:a", version.ref = "x" }`, `{ group = "g", name = "a", version = "1" }`
    /// or `"g:a:1"`.
    private func library(from value: String) -> PackageDependency? {
        if value.hasPrefix("\"") {
            let parts = Self.unquoted(value).split(separator: ":").map(String.init)
            guard parts.count >= 2 else { return nil }
            return PackageDependency(name: parts[0] + ":" + parts[1], url: nil,
                                     requirement: parts.count > 2 ? parts[2] : nil, isLocal: false)
        }
        func field(_ name: String) -> String? {
            GradleProject.firstMatch(#"(?:^|[{,\s])"# + NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*"([^"]+)""#, in: value)
        }
        let coordinates = field("module") ?? {
            guard let group = field("group"), let name = field("name") else { return nil }
            return group + ":" + name
        }()
        guard let coordinates else { return nil }
        let requirement = field("version.ref").map { "ref:" + $0 } ?? field("version")
        return PackageDependency(name: coordinates, url: nil, requirement: requirement, isLocal: false)
    }

    static func normalised(_ key: String) -> String {
        key.lowercased().replacingOccurrences(of: "-", with: ".").replacingOccurrences(of: "_", with: ".")
    }

    static func unquoted(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
    }
}
