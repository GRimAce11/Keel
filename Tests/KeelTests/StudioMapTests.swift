import Foundation
import Testing
@testable import KeelKit

@Suite("Studio map", .enabled(if: CLIRunner.hostReadsIOS))
struct StudioCommandTests {

    private func project(_ source: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("studio-\(UUID().uuidString)")
        let sources = root.appendingPathComponent("Sources/App")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try """
            // swift-tools-version: 6.0
            import PackageDescription
            let package = Package(name: "App", targets: [.target(name: "App")])
            """.write(to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try source.write(to: sources.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        return root
    }

    private let source = """
        struct ProfileView {
            let model: ProfileModel
        }
        struct ProfileModel {}
        """

    @Test("The page holds the types and the link between them")
    func drawsTypesAndLinks() throws {
        let root = try project(source)
        defer { try? FileManager.default.removeItem(at: root) }
        let map = StudioMap(model: try ProjectScanner(root: root).scan())

        let page = map.data()
        #expect(page.nodes.map(\.id).sorted() == ["ProfileModel", "ProfileView"])
        #expect(page.edges.count == 1)
        #expect(page.nodes[page.edges[0].s].id == "ProfileView")
        #expect(page.nodes[page.edges[0].t].id == "ProfileModel")

        let html = try map.html()
        #expect(StudioMap.isGenerated(html))
        #expect(!html.contains("__DATA__"))
        #expect(!html.contains("__TITLE__"))
    }

    @Test("It refuses to replace a file it did not write, and replaces its own")
    func guardsExistingFiles() throws {
        let root = try project(source)
        defer { try? FileManager.default.removeItem(at: root) }
        let output = root.appendingPathComponent("map.html")
        try "mine".write(to: output, atomically: true, encoding: .utf8)
        let arguments = ["studio", "--path", root.path, "--output", output.path]

        #expect(try !CLIRunner.run(arguments, input: "").succeeded)
        #expect(try String(contentsOf: output, encoding: .utf8) == "mine")

        #expect(try CLIRunner.run(arguments + ["--force"], input: "").succeeded)
        #expect(try CLIRunner.run(arguments, input: "").succeeded)
    }

    @Test("--open hands the page to the system's opener; without a terminal nothing else does")
    func opensOnRequest() throws {
        let root = try project(source)
        defer { try? FileManager.default.removeItem(at: root) }

        // A stand-in first on the path, so no browser starts.
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let opened = root.appendingPathComponent("opened.txt")
        let opener = bin.appendingPathComponent("open")
        try "#!/bin/sh\necho \"$1\" > '\(opened.path)'\n"
            .write(to: opener, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)
        let path = bin.path + ":" + (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")

        let output = root.appendingPathComponent("map.html")
        let arguments = ["studio", "--path", root.path, "--output", output.path]

        #expect(try CLIRunner.run(arguments, environment: ["PATH": path], input: "").succeeded)
        #expect(try CLIRunner.run(arguments + ["--no-open"], environment: ["PATH": path], input: "").succeeded)
        #expect(!FileManager.default.fileExists(atPath: opened.path))

        #expect(try CLIRunner.run(arguments + ["--open"], environment: ["PATH": path], input: "").succeeded)
        let argument = try String(contentsOf: opened, encoding: .utf8)
        #expect(argument.hasSuffix("map.html\n"))
    }
}
