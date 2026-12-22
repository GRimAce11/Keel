import Foundation

/// Summarises the Swift source in a project directory.
///
/// This reads imports and a small set of textual markers. It is deliberately
/// shallow: it answers "is this a SwiftUI codebase" without claiming to
/// understand the code. Structural questions — what conforms to what, which
/// types are ViewModels — need a real parser, which is a later phase.
struct SourceScanner {

    /// Directories that are never the project's own source.
    private static let excludedDirectories: Set<String> = [
        ".build", ".git", "DerivedData", "Pods", "Carthage",
        "node_modules", "build", ".swiftpm", "vendor",
    ]

    let root: URL
    var platform: Platform = .iOS

    /// - Parameter files: the files to summarise, where not everything under
    ///   `root` is the project's: a package's targets.
    func scan(_ files: [URL]? = nil) -> SourceSummary {
        var fileCount = 0
        var lineCount = 0

        let markers = platform == .android ? Self.androidMarkers : Self.markers
        var found: Set<String> = []
        for file in files ?? sourceFiles() {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            fileCount += 1
            lineCount += text.lazy.filter { $0 == "\n" }.count + 1

            for (marker, needles) in markers where !found.contains(marker) {
                if needles.contains(where: text.contains) {
                    found.insert(marker)
                }
            }
        }

        return SourceSummary(
            swiftFileCount: fileCount,
            lineCount: lineCount,
            importsSwiftUI: found.contains("swiftui"),
            importsUIKit: found.contains("uikit"),
            usesObservationMacro: found.contains("observable"),
            usesObservableObject: found.contains("observableobject"),
            usesAsyncAwait: found.contains("async"),
            usesCombine: found.contains("combine"),
            usesSwiftData: found.contains("swiftdata"),
            usesCoreData: found.contains("coredata"),
            usesSwiftTesting: found.contains("swifttesting"),
            usesXCTest: found.contains("xctest")
        )
    }

    /// Marker name to the substrings that prove it.
    ///
    /// Import statements are matched with the trailing newline so `import
    /// UIKit` does not also match a file importing `UIKitCore`, and so a
    /// mention inside a comment is less likely to count.
    private static let markers: [String: [String]] = [
        "swiftui": ["import SwiftUI\n"],
        "uikit": ["import UIKit\n"],
        "combine": ["import Combine\n"],
        "swiftdata": ["import SwiftData\n"],
        "coredata": ["import CoreData\n"],
        "swifttesting": ["import Testing\n"],
        "xctest": ["import XCTest\n"],
        "observable": ["@Observable"],
        "observableobject": ["ObservableObject"],
        "async": ["async ", "await "],
    ]

    /// The same signals, as an Android project shows them. The summary's
    /// fields keep their Swift names; `Platform` says how to read them.
    private static let androidMarkers: [String: [String]] = [
        "swiftui": ["import androidx.compose."],
        "uikit": ["import android.widget.", "import androidx.fragment.", "import androidx.recyclerview.", "setContentView("],
        "combine": ["import io.reactivex"],
        "swiftdata": ["import androidx.room."],
        "coredata": ["import io.realm"],
        "swifttesting": ["import org.junit.jupiter."],
        "xctest": ["import org.junit.", "import androidx.test."],
        "observable": ["StateFlow", "mutableStateOf"],
        "observableobject": ["LiveData"],
        "async": ["suspend fun", "import kotlinx.coroutines"],
    ]

    func swiftFiles() -> [URL] { sourceFiles() }

    func sourceFiles() -> [URL] {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var results: [URL] = []
        for case let url as URL in enumerator {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false

            if isDirectory {
                // Skipping the whole subtree rather than filtering afterwards:
                // Pods and DerivedData can hold far more source than the
                // project itself, and would dominate every count.
                let excluded = platform == .android ? Platform.excludedDirectories : Self.excludedDirectories
                if excluded.contains(url.lastPathComponent) {
                    enumerator.skipDescendants()
                }
                continue
            }

            if url.pathExtension == platform.sourceExtension {
                results.append(url)
            }
        }
        return results
    }
}
