import Foundation

/// Which kind of project Keel is reading.
///
/// Everything after parsing — the type graph, the architecture rules, the
/// brief, `where`, `impact` and the MCP tools — works from declarations and
/// references, and does not care which language produced them. What differs is
/// how a project is found and parsed, and the words a report uses: an Android
/// screen is a composable, not a SwiftUI view.
public enum Platform: String, Codable, Sendable, Equatable {
    case iOS = "ios"
    case android

    public var displayName: String {
        switch self {
        case .iOS: return "iOS"
        case .android: return "Android"
        }
    }

    /// The source files Keel parses.
    var sourceExtension: String {
        switch self {
        case .iOS: return "swift"
        case .android: return "kt"
        }
    }

    /// "Swift file" / "Kotlin file", for counts.
    var sourceFileNoun: String {
        switch self {
        case .iOS: return "Swift file"
        case .android: return "Kotlin file"
        }
    }

    /// `iphoneos` -> `iOS`. Reported as the name a developer would use.
    public static func displayName(forSDK sdk: String) -> String {
        switch sdk.lowercased() {
        case let value where value.hasPrefix("iphone"): return "iOS"
        case let value where value.hasPrefix("macosx"): return "macOS"
        case let value where value.hasPrefix("watch"): return "watchOS"
        case let value where value.hasPrefix("appletv"): return "tvOS"
        case let value where value.hasPrefix("xr"): return "visionOS"
        default: return sdk
        }
    }

    /// Directories that hold build output or vendored code rather than the
    /// project's own source.
    static let excludedDirectories: Set<String> = [
        ".build", ".git", "DerivedData", "Pods", "Carthage", "node_modules", "build",
        ".swiftpm", "vendor", "fastlane", ".gradle", ".idea", ".kotlin", "generated", ".cxx",
    ]
}
