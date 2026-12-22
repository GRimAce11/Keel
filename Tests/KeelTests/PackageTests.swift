import Foundation
import Testing
@testable import KeelKit

/// A Swift package is read from its manifest: targets are modules, and only
/// their folders are read.
@Suite("Swift packages")
struct PackageTests {

    private static let manifest = """
        // swift-tools-version: 5.9
        import PackageDescription

        let package = Package(
            name: "Waves",
            platforms: [.iOS(.v17), .watchOS(.v10), .macOS(.v10_15)],
            products: [.library(name: "Waves", targets: ["Waves"])],
            dependencies: [
                .package(url: "https://github.com/acme/Numerics.git", from: "1.0.0"),
                .package(path: "../Local"),
            ],
            targets: [
                .target(name: "Core"),
                .target(
                    name: "Waves",
                    dependencies: [.target(name: "Core"), .product(name: "Numerics", package: "Numerics")],
                    path: "Library",
                    exclude: ["Ignored"]
                ),
                .testTarget(name: "Checks", dependencies: ["Waves"], path: "Spec"),
            ]
        )
        """

    private static let files = [
        "Package.swift": manifest,
        "Sources/Core/Sample.swift": "public struct Sample {}\n",
        "Library/Waveform.swift": """
            import Core
            import SwiftUI
            public struct Waveform: View {
                let sample: Sample
                public var body: some View { EmptyView() }
            }
            """,
        "Library/Ignored/Old.swift": "struct Old {}\n",
        "Spec/WaveformChecks.swift": "import Testing\nstruct WaveformStub {}\n",
        "Demo/DemoApp.swift": "struct DemoApp {}\n",
    ]

    /// Writes the files into a new folder and hands it to `body`.
    private static func withFolder<T>(_ files: [String: String], _ body: (URL) throws -> T) throws -> T {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-package-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for (path, contents) in files {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try contents.write(to: file, atomically: true, encoding: .utf8)
        }
        return try body(root)
    }

    @Test("Targets become modules, and only their folders are read")
    func readsTargets() throws {
        try Self.withFolder(Self.files) { root in
            let model = try ProjectScanner(root: root).scan()

            #expect(model.name == "Waves")
            #expect(model.isSwiftPackage)
            #expect(model.allTargets.map(\.name) == ["Core", "Waves", "Checks"])
            #expect(model.modules.map(\.name) == ["Core", "Waves"])
            #expect(model.testTargets.map(\.name) == ["Checks"])
            #expect(model.source.swiftFileCount == 3)
            #expect(model.platforms == ["iOS", "macOS", "watchOS"])
            #expect(model.minimumDeploymentTarget == "17.0")
            #expect(model.swiftVersion == "5.0")
            #expect(model.dependencies.map(\.name) == ["Local", "Numerics"])
            #expect(model.unread == nil)
        }
    }

    @Test("The graphs join targets, and leave a test target out by its folder")
    func buildsGraphs() throws {
        try Self.withFolder(Self.files) { root in
            let model = try ProjectScanner(root: root).scan()

            #expect(model.typeGraph.references(to: "Sample").map(\.from).contains("Waveform"))
            #expect(!model.typeGraph.nodes.map(\.name).contains("WaveformStub"))
            #expect(model.importGraph.edges.contains { $0.module == "Core" && $0.kind == .project })
        }
    }

    @Test("Signals come from the code, and a package is told nothing about schemes")
    func readsSignalsFromTheCode() throws {
        var files = Self.files
        // What a code generator holds: another file's source, in a string.
        files["Sources/Core/Template.swift"] = #"""
            // Not a use of ObservableObject.
            public let template = """
            import SwiftData
            import UIKit
            @Observable final class Store {}
            """
            """#
        try Self.withFolder(files) { root in
            let model = try ProjectScanner(root: root).scan()

            #expect(model.source.importsSwiftUI)
            #expect(!model.source.importsUIKit)
            #expect(!model.source.usesSwiftData)
            #expect(!model.source.usesObservationMacro)
            #expect(!model.source.usesObservableObject)
            let brief = AgentBrief(model: model).text()
            #expect(!brief.contains("unshared"))
            #expect(!brief.contains("Run `keel check`"))
        }
    }

    @Test("A demo app below a package is named as not read")
    func namesTheDemo() throws {
        var files = Self.files
        files["Demo/Demo.xcodeproj/project.pbxproj"] = ""
        try Self.withFolder(files) { root in
            let model = try ProjectScanner(root: root).scan()

            #expect(model.isSwiftPackage)
            #expect(model.source.swiftFileCount == 3)
            #expect(model.unread?.contains("Demo/Demo.xcodeproj") == true)
            #expect(AgentBrief(model: model).text().contains("Demo/Demo.xcodeproj"))
        }
    }

    @Test("Targets built in code are reported as incomplete")
    func saysWhenIncomplete() throws {
        try Self.withFolder([
            "Package.swift": """
                // swift-tools-version: 6.0
                import PackageDescription
                let extra = "Extra"
                let package = Package(name: "Half", targets: [.target(name: "Half"), .target(name: extra)])
                """,
            "Sources/Half/Half.swift": "struct Half {}\n",
        ]) { root in
            let model = try ProjectScanner(root: root).scan()

            #expect(model.allTargets.map(\.name) == ["Half"])
            #expect(model.unread?.contains("in code") == true)
        }
    }

    @Test("A package with nothing readable says so")
    func refusesAnEmptyPackage() throws {
        try Self.withFolder(["Package.swift": "// swift-tools-version: 6.0\n"]) { root in
            #expect(throws: ProjectScanner.ScanError.self) {
                try ProjectScanner(root: root).scan()
            }
        }
    }
}
