import Foundation

/// The language mode each file is compiled in, for rules about behaviour that
/// only Swift 6 mode has.
///
/// Answered per file, not from `ProjectModel.swiftVersion`: that is the highest
/// across all targets, so one package in Swift 6 mode would speak for a Swift 5
/// app.
struct LanguageModes {

    private let root: URL
    private let targets: [Target]

    init(model: ProjectModel) {
        root = URL(fileURLWithPath: model.rootPath)
        targets = model.allTargets.filter { !$0.productType.isTestBundle }
    }

    /// True only when the mode is known to be older than 6. A setting that
    /// cannot be read, such as one held in an `.xcconfig`, is not proof.
    func isBeforeSwift6(_ path: String) -> Bool {
        // A local package is compiled in its own mode, whatever the app's is.
        if let local = localPackage(containing: path) {
            let target = local.manifest.targets.first { target in
                let folder = target.path ?? "Sources/\(target.name)"
                return local.path.hasPrefix(folder + "/")
            }
            return Self.isOld(target?.languageMode ?? local.manifest.swiftVersion)
        }

        let resolver = FileOwnershipResolver(targets: targets, modules: [], features: [])
        if let name = resolver.ownership(of: path).target,
           let target = targets.first(where: { $0.name == name }) {
            return Self.isOld(target.swiftVersion)
        }
        // No target's folder holds it, so every target has to agree.
        return !targets.isEmpty && targets.allSatisfy { Self.isOld($0.swiftVersion) }
    }

    /// The nearest manifest below the root, and the file's path from it. The
    /// root's own package is already described by the model's targets.
    private func localPackage(containing path: String) -> (manifest: PackageManifest, path: String)? {
        var folders = path.split(separator: "/").map(String.init)
        var rest = [folders.popLast() ?? path]

        while !folders.isEmpty {
            let manifest = root.appendingPathComponent(folders.joined(separator: "/") + "/Package.swift")
            if let source = try? String(contentsOf: manifest, encoding: .utf8) {
                return (PackageManifest(source: source), rest.joined(separator: "/"))
            }
            rest.insert(folders.removeLast(), at: 0)
        }
        return nil
    }

    private static func isOld(_ version: String?) -> Bool {
        guard let version, let major = Int(version.prefix { $0 != "." }) else { return false }
        return major < 6
    }
}
