import Foundation

/// What Keel needs from an Xcode project, in either of its two formats.
protocol XcodeProjectFile {
    var objectVersion: Int { get }
    var usesSynchronizedFolders: Bool { get }
    func targets() -> [Target]
    func configurationNames() -> [String]
    func packages() -> [PackageDependency]
    func packageProductNames() -> Set<String>
}

/// Reads an Xcode `project.xcproj`, the newer replacement for
/// `project.pbxproj`: JSON with comments and trailing commas, where targets,
/// folders and packages are named rather than referred to by identifier.
struct XCProjFile: XcodeProjectFile {

    private let root: [String: Any]
    private let path: URL

    /// The format has no `objectVersion`.
    let objectVersion = 0

    /// `path` is the `.xcodeproj`.
    init(path: URL) throws {
        self.path = path
        guard
            let data = try? Data(contentsOf: path.appendingPathComponent("project.xcproj")),
            let root = try? JSONSerialization.jsonObject(with: Self.plainJSON(data)) as? [String: Any]
        else {
            throw PBXProjectFile.ParseError.malformed(path: path.lastPathComponent)
        }
        self.root = root
    }

    /// Drops comments and trailing commas, leaving strings alone. Linux's
    /// Foundation has no option to accept them.
    static func plainJSON(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        /// Where a comma sits that only space and comments have followed.
        var comma: Int?
        var index = 0

        func starts(_ pair: String) -> Bool {
            index + 1 < bytes.count && bytes[index...index + 1].elementsEqual(pair.utf8)
        }

        while index < bytes.count {
            let byte = bytes[index]
            if starts("//") {
                while index < bytes.count, bytes[index] != UInt8(ascii: "\n") { index += 1 }
            } else if starts("/*") {
                index += 2
                while index < bytes.count, !starts("*/") { index += 1 }
                index += 2
            } else if byte == UInt8(ascii: "\"") {
                // Copy the whole string, an escaped character with its slash.
                var end = index + 1
                while end < bytes.count, bytes[end] != UInt8(ascii: "\"") {
                    end += bytes[end] == UInt8(ascii: "\\") ? 2 : 1
                }
                let next = min(end + 1, bytes.count)
                output += bytes[index..<next]
                index = next
                comma = nil
            } else {
                if byte == UInt8(ascii: ",") {
                    comma = output.count
                } else if byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") {
                    if let comma { output[comma] = UInt8(ascii: " ") }
                    comma = nil
                } else if !" \t\r\n".utf8.contains(byte) {
                    comma = nil
                }
                output.append(byte)
                index += 1
            }
        }
        return Data(output)
    }

    var usesSynchronizedFolders: Bool {
        func hasFolder(_ entries: [[String: Any]]) -> Bool {
            entries.contains {
                $0["kind"] as? String == "folder" || hasFolder($0["children"] as? [[String: Any]] ?? [])
            }
        }
        return hasFolder(list("files", in: root))
    }

    private func list(_ key: String, in object: [String: Any]) -> [[String: Any]] {
        object[key] as? [[String: Any]] ?? []
    }

    // MARK: - Targets

    func targets() -> [Target] {
        let projectSettings = settings(of: root, configurationFiles: "configurations")

        return list("targets", in: root).compactMap { target in
            guard let name = target["name"] as? String else { return nil }
            let own = settings(of: target, configurationFiles: "specialized-configurations")

            func setting(_ key: String) -> String? {
                own[key] ?? projectSettings[key]
            }

            // Written without the prefix the older format carries. An
            // aggregate target has none.
            let productType = (target["product-type"] as? String)
                .map { ProductType(identifier: "com.apple.product-type." + $0) } ?? .other

            return Target(
                name: name,
                productType: productType,
                bundleIdentifier: setting("PRODUCT_BUNDLE_IDENTIFIER"),
                deploymentTarget: setting("IPHONEOS_DEPLOYMENT_TARGET")
                    ?? setting("MACOSX_DEPLOYMENT_TARGET")
                    ?? setting("WATCHOS_DEPLOYMENT_TARGET")
                    ?? setting("TVOS_DEPLOYMENT_TARGET"),
                swiftVersion: setting("SWIFT_VERSION"),
                platform: setting("SDKROOT"),
                strictConcurrency: setting("SWIFT_STRICT_CONCURRENCY"),
                defaultActorIsolation: setting("SWIFT_DEFAULT_ACTOR_ISOLATION")
            )
        }
    }

    /// One value per setting. Where configurations differ the first one wins,
    /// as it does for `project.pbxproj`; conditions on anything but the
    /// configuration, such as `[sdk=…]`, are left out.
    private func settings(of object: [String: Any], configurationFiles key: String) -> [String: String] {
        let written = object["build-settings"] as? [String: Any] ?? [:]
        var merged = written.compactMapValues { $0 as? String }.filter { !$0.key.contains("[") }

        for configuration in configurationNames() {
            let suffix = "[config=\(configuration)]"
            for (name, value) in written where name.hasSuffix(suffix) {
                let plain = String(name.dropLast(suffix.count))
                guard !plain.contains("["), merged[plain] == nil, let string = value as? String else { continue }
                merged[plain] = string
            }
        }

        // Only the language mode is taken from an `.xcconfig`.
        if merged["SWIFT_VERSION"] == nil {
            let entries = object[key] as? [Any] ?? []
            for case let entry as [String: Any] in entries {
                guard let file = configurationFile(entry["file"]),
                      let version = XCConfig.value(of: "SWIFT_VERSION", in: file)
                else { continue }
                merged["SWIFT_VERSION"] = version
                break
            }
        }
        return merged
    }

    /// A path from the project's folder, or one inside a synchronized folder.
    private func configurationFile(_ value: Any?) -> URL? {
        let folder = path.deletingLastPathComponent()
        if let file = value as? String {
            return folder.appendingPathComponent(file)
        }
        guard let file = value as? [String: Any],
              let anchor = file["anchor"] as? String,
              let relative = file["relative-path"] as? String
        else { return nil }
        return folder.appendingPathComponent(anchor).appendingPathComponent(relative)
    }

    // MARK: - Configurations

    /// A name, or a name with the `.xcconfig` it is based on.
    func configurationNames() -> [String] {
        (root["configurations"] as? [Any] ?? []).compactMap {
            $0 as? String ?? ($0 as? [String: Any])?["name"] as? String
        }
    }

    // MARK: - Packages

    func packageProductNames() -> Set<String> {
        Set(
            list("targets", in: root)
                .flatMap { target -> [[String: Any]] in
                    list("package-product-members", in: target)
                        + (target["dependencies"] as? [Any] ?? [])
                            .compactMap { $0 as? [String: Any] }
                            .filter { $0["kind"] as? String == "package" }
                }
                .compactMap { $0["product-name"] as? String }
        )
    }

    func packages() -> [PackageDependency] {
        list("packages", in: root).compactMap { package in
            switch package["kind"] as? String {
            case "remote":
                guard let url = package["repository"] as? String else { return nil }
                return PackageDependency(
                    name: PBXProjectFile.packageName(fromRepositoryURL: url),
                    url: url,
                    requirement: Self.describe(requirement: package["version"]),
                    isLocal: false
                )
            case "local":
                guard let relative = package["path"] as? String else { return nil }
                return PackageDependency(
                    name: (relative as NSString).lastPathComponent,
                    url: relative,
                    requirement: "local",
                    isLocal: true
                )
            default:
                return nil
            }
        }
    }

    /// The same short forms `PBXProjectFile` writes. An exact version is
    /// `"version"`.
    static func describe(requirement: Any?) -> String? {
        guard let requirement = requirement as? [String: Any],
              let entry = requirement.first,
              let text = entry.value as? String
        else { return nil }

        switch entry.key {
        case "up-to-next-major-version": return "from \(text)"
        case "up-to-next-minor-version": return "up to next minor from \(text)"
        case "version": return "exactly \(text)"
        case "version-range": return text.replacingOccurrences(of: "..<", with: " ..< ")
        case "branch": return "branch \(text)"
        case "revision": return "revision \(text.prefix(7))"
        default: return entry.key
        }
    }
}
