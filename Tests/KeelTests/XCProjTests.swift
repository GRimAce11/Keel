import Foundation
import Testing
@testable import KeelKit

/// The newer `project.xcproj`, read where there is no `project.pbxproj`.
@Suite("project.xcproj")
struct XCProjTests {

    private static let project = """
        // A comment, which Xcode allows.
        {
          "configurations": [
            "Debug",
            { "name": "Release", "file": "Config/Release.xcconfig" },
          ],
          "packages": [
            { "kind": "remote", "repository": "https://github.com/groue/GRDB.swift",
              "version": { "up-to-next-major-version": "7.0.0" } },
            { "kind": "local", "path": "Packages/Core" },
          ],
          "files": [
            { "kind": "folder", "path": "App", "target-membership": [ "App" ] },
          ],
          "targets": [
            {
              "name": "App",
              "product-type": "application",
              "package-product-members": [ { "package": "GRDB", "product-name": "GRDB" } ],
              "build-settings": {
                "PRODUCT_BUNDLE_IDENTIFIER[config=Release]": "com.acme.app",
                "PRODUCT_BUNDLE_IDENTIFIER[config=Debug]": "com.acme.app.debug",
                "SWIFT_VERSION[sdk=macosx*]": "6.0",
              },
            },
            { "name": "AppTests", "product-type": "bundle.unit-test" },
            { "name": "Lint", "kind": "aggregate" },
          ],
          "build-settings": { "IPHONEOS_DEPLOYMENT_TARGET": "17.0" },
        }
        """

    @Test("Comments and trailing commas are dropped, strings are left alone")
    func plainJSON() throws {
        let source = #"""
            // top
            { "url": "https://a.b/*c*/", "quote": "say \"hi,}\"", /* gone */
              "list": [1, 2, /* last */ ], "slash": "\\",
            }
            """#
        let data = XCProjFile.plainJSON(Data(source.utf8))
        let read = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(read["url"] as? String == "https://a.b/*c*/")
        #expect(read["quote"] as? String == #"say "hi,}""#)
        #expect(read["list"] as? [Int] == [1, 2])
        #expect(read["slash"] as? String == #"\"#)
    }

    @Test("Targets, settings, packages and folders are read")
    func reads() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-xcproj-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        func write(_ source: String, to path: String) throws {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try source.write(to: file, atomically: true, encoding: .utf8)
        }
        try write(Self.project, to: "App.xcodeproj/project.xcproj")
        try write("SWIFT_VERSION = 5.0\n", to: "Config/Release.xcconfig")
        try write("struct Home {}\n", to: "App/Home.swift")

        let model = try ProjectScanner(root: root).scan()

        #expect(model.allTargets.map(\.name) == ["App", "AppTests", "Lint"])
        #expect(model.allTargets.map(\.productType) == [.application, .unitTestBundle, .other])
        let app = try #require(model.allTargets.first)
        #expect(app.bundleIdentifier == "com.acme.app.debug")
        #expect(app.deploymentTarget == "17.0")
        #expect(app.swiftVersion == "5.0")
        #expect(model.dependencies.map(\.name) == ["Core", "GRDB.swift"])
        #expect(model.dependencies.map(\.requirement) == ["local", "from 7.0.0"])
        #expect(model.configurations.map(\.name) == ["Debug", "Release"])
        #expect(model.projects.first?.usesSynchronizedFolders == true)
    }
}
