import Foundation

/// Summarises the Swift source in a project directory.
///
/// Finds the files and answers shallow questions about them, such as "is this
/// a SwiftUI codebase": from the parsed source for Swift, and from textual
/// markers for Kotlin.
struct SourceScanner {

    /// Directories that are never the project's own source.
    private static let excludedDirectories: Set<String> = [
        ".build", ".git", "DerivedData", "Pods", "Carthage",
        "node_modules", "build", ".swiftpm", "vendor",
    ]

    let root: URL
    var platform: Platform = .iOS

    /// - Parameters:
    ///   - files: the files to summarise, where not everything under `root` is
    ///     the project's: a package's targets.
    ///   - analysis: the same files parsed. Where given, the signals are read
    ///     from it, so that `import SwiftData` in a string or a comment counts
    ///     for nothing. Kotlin is matched as text.
    func scan(_ files: [URL]? = nil, analysis: SourceAnalysis? = nil) -> SourceSummary {
        var fileCount = 0
        var lineCount = 0

        let markers = analysis == nil ? Self.androidMarkers : [:]
        var found = analysis.map(Self.signals) ?? []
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

    /// The signals a parsed Swift project shows.
    private static func signals(in analysis: SourceAnalysis) -> Set<String> {
        // `import struct SwiftUI.View` is an import of SwiftUI.
        let modules = Set(analysis.files.flatMap(\.importedModules).map {
            String($0.prefix { $0 != "." })
        })
        let types = analysis.types

        let signals: [String: Bool] = [
            "swiftui": modules.contains("SwiftUI"),
            "uikit": modules.contains("UIKit"),
            "combine": modules.contains("Combine"),
            "swiftdata": modules.contains("SwiftData"),
            "coredata": modules.contains("CoreData"),
            "swifttesting": modules.contains("Testing"),
            "xctest": modules.contains("XCTest"),
            "observable": types.contains { $0.attributes.contains("Observable") },
            "observableobject": types.contains { $0.conforms(to: "ObservableObject") },
            "async": analysis.asyncFunctionCount > 0,
        ]
        return Set(signals.filter(\.value).keys)
    }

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
