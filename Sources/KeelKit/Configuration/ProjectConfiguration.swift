import Foundation

/// Everything needed to generate a project, validated and resolved.
///
/// Built once from either the interactive prompts or command line flags, so
/// generation never has to care which one the developer used. Codable so a
/// configuration can be recorded alongside the project it produced.
public struct ProjectConfiguration: Codable, Equatable, Sendable {

    public let platform: Platform
    public let name: ProjectName
    /// The bundle identifier, or on Android the application id and package.
    public let bundleIdentifier: String
    public let minimumIOSVersion: String
    /// The minimum Android API level.
    public let minimumSDK: String
    public let components: Set<Component>

    /// Components dropped because something they depend on is absent.
    ///
    /// Reported rather than applied silently — a project that quietly differs
    /// from what was asked for is worse than one that explains itself.
    public let adjustments: [Adjustment]

    public struct Adjustment: Codable, Equatable, Sendable {
        public let component: Component
        public let reason: String
    }

    // MARK: - Defaults

    public enum Defaults {
        /// `@Observable` requires iOS 17, and Xcode 16's synchronized folder
        /// groups are what keep the project file out of the way. Both floors
        /// land in the same place.
        public static let minimumIOSVersion = "17.0"
        public static let bundleIdentifierPrefix = "com.example"
        /// Android 8.0.
        public static let minimumSDK = "26"
    }

    // MARK: - Init

    public init(
        name: ProjectName,
        bundleIdentifierPrefix: String = Defaults.bundleIdentifierPrefix,
        minimumIOSVersion: String = Defaults.minimumIOSVersion,
        components: Set<Component> = Set(Component.allCases),
        platform: Platform = .iOS,
        minimumSDK: String = Defaults.minimumSDK
    ) {
        self.platform = platform
        self.name = name
        self.bundleIdentifier = "\(bundleIdentifierPrefix)."
            + (platform == .android ? name.packageSegment : name.slug)
        self.minimumIOSVersion = minimumIOSVersion
        self.minimumSDK = minimumSDK

        let resolution = Self.resolve(components)
        self.components = resolution.components
        self.adjustments = resolution.adjustments
    }

    // MARK: - Validation

    /// Why this cannot be generated, or nil when it can. Only Android is
    /// checked: there a bad package or SDK level fails the first build.
    public var validationError: String? {
        guard platform == .android else { return nil }

        let segments = bundleIdentifier.split(separator: ".", omittingEmptySubsequences: false)
        let isValid = segments.allSatisfy { segment in
            guard let first = segment.first, first.isASCII, first.isLetter else { return false }
            return segment.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
                && !ProjectName.isReservedPackageSegment(String(segment))
        }
        guard isValid else {
            return "\"\(bundleIdentifier)\" is not a valid Android package name. "
                + "Use letters, digits and underscores, as in com.example."
        }
        guard let level = Int(minimumSDK), (26...36).contains(level) else {
            return "The minimum SDK has to be an API level from 26 to 36, not \"\(minimumSDK)\"."
        }
        return nil
    }

    // MARK: - Dependency resolution

    /// Drops any component whose requirements are not met, iterating to a fixed
    /// point so a chain of dependencies settles in one pass.
    private static func resolve(
        _ requested: Set<Component>
    ) -> (components: Set<Component>, adjustments: [Adjustment]) {
        var resolved = requested
        var adjustments: [Adjustment] = []
        var didChange = true

        while didChange {
            didChange = false
            for component in resolved.sorted(by: { $0.rawValue < $1.rawValue }) {
                let missing = component.requires.filter { !resolved.contains($0) }
                guard !missing.isEmpty else { continue }

                resolved.remove(component)
                adjustments.append(
                    Adjustment(
                        component: component,
                        reason: "needs \(missing.map(\.title).joined(separator: " and "))"
                    )
                )
                didChange = true
            }
        }

        return (resolved, adjustments)
    }

    // MARK: - Queries

    public func includes(_ component: Component) -> Bool {
        components.contains(component)
    }
}
