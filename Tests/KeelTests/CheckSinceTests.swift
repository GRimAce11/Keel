import Foundation
import Testing
@testable import KeelKit

/// What `keel check --since` is made of: a revision read back, and matched
/// against today's findings the way a baseline matches them.
@Suite("keel check --since")
struct CheckSinceTests {

    private func write(_ source: String, to path: String, in root: URL) throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try source.write(to: file, atomically: true, encoding: .utf8)
    }

    private func git(_ arguments: [String], in root: URL) {
        let identity = ["-c", "user.name=Keel", "-c", "user.email=keel@example.invalid",
                        "-c", "commit.gpgsign=false"]
        #expect(Shell.run("git", identity + arguments, in: root).succeeded)
    }

    @Test("A package in a subfolder reports only what was added", .enabled(if: Shell.isAvailable("git")))
    func reportsOnlyNewFindings() throws {
        let repository = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-since-\(UUID().uuidString)")
        let root = repository.appendingPathComponent("ios")
        defer { try? FileManager.default.removeItem(at: repository) }

        try write(
            """
            // swift-tools-version: 6.0
            import PackageDescription
            let package = Package(name: "Probe", targets: [.target(name: "Probe")])
            """,
            to: "Package.swift", in: root
        )
        try write("struct A { let b: B? }\n", to: "Sources/Probe/Features/Alpha/A.swift", in: root)
        try write("struct B {}\n", to: "Sources/Probe/Features/Beta/B.swift", in: root)
        git(["init", "-q"], in: repository)
        git(["add", "-A"], in: repository)
        git(["commit", "-qm", "base"], in: repository)

        try write("struct Back { let a: A }\n", to: "Sources/Probe/Features/Beta/Back.swift", in: root)

        let earlier = ProjectChecker(model: try GitRevision.scan("HEAD", of: root, platform: nil)).check()
        let now = ProjectChecker(model: try ProjectScanner(root: root).scan()).check()
        let added = CheckBaseline(recording: earlier).apply(to: now).remaining

        #expect(added.map(\.rule) == ["feature-dependency-cycle"])
    }
}
