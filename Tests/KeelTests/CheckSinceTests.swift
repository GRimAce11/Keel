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

    private func warning(_ location: String, _ message: String = "loads once") -> Diagnostic {
        Diagnostic(rule: "probe", severity: .warning, message: message, location: location)
    }

    private func added(
        before: [String: String], _ old: [Diagnostic], after: [String: String], _ new: [Diagnostic]
    ) throws -> [String?] {
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-compare-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let earlier = base.appendingPathComponent("before")
        let now = base.appendingPathComponent("after")
        for (path, source) in before { try write(source, to: path, in: earlier) }
        for (path, source) in after { try write(source, to: path, in: now) }
        return RevisionComparison.added(
            since: .init(diagnostics: old, root: earlier),
            in: .init(diagnostics: new, root: now)
        ).map(\.location)
    }

    @Test("Fixing one finding does not hide another added to the same file")
    func differentFindingSameFile() throws {
        let found = try added(
            before: ["A.swift": "alpha\n"], [warning("A.swift:1", "alpha")],
            after: ["A.swift": "beta\n"], [warning("A.swift:1", "beta")]
        )
        #expect(found == ["A.swift:1"])
    }

    @Test("The added one of two alike is reported, whichever side it is on")
    func pointsAtTheNewOne() throws {
        let found = try added(
            before: ["A.swift": "x\nif a {\n"], [warning("A.swift:2")],
            after: ["A.swift": "if a {\ny\nx\nif a {\n"], [warning("A.swift:1"), warning("A.swift:4")]
        )
        #expect(found == ["A.swift:1"])
    }

    @Test("A renamed file's findings are not new")
    func renamed() throws {
        let found = try added(
            before: ["A.swift": "if a {\n"], [warning("A.swift:1")],
            after: ["B.swift": "if a {\n"], [warning("B.swift:1")]
        )
        #expect(found.isEmpty)
    }

    @Test("Locations are read from the project's folder, not the one check ran in")
    func projectInASubfolder() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-nested-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        try write("{ objects = { P = { isa = PBXProject; }; }; rootObject = P; }\n",
                  to: "ios/App.xcodeproj/project.pbxproj", in: base)
        try write("struct A {}\n", to: "ios/A.swift", in: base)

        let model = try ProjectScanner(root: base).scan()
        let snapshot = RevisionComparison.Snapshot(diagnostics: [warning("A.swift:1")], of: model)
        #expect(snapshot.lines["A.swift"]?.first == "struct A {}")
    }

    @Test("CRLF files are matched by line, so a different finding is still new")
    func windowsLineEndings() throws {
        let found = try added(
            before: ["A.swift": "x\r\nalpha\r\n"], [warning("A.swift:2")],
            after: ["A.swift": "beta\r\nx\r\n"], [warning("A.swift:1")]
        )
        #expect(found == ["A.swift:1"])
    }

    @Test("Names that differ by a digit are different findings")
    func digitsInNames() throws {
        let found = try added(
            before: [:], [warning("App.xcodeproj", "The Dev1 scheme is not shared.")],
            after: [:], [warning("App.xcodeproj", "The Dev2 scheme is not shared.")]
        )
        #expect(found == ["App.xcodeproj"])
    }

    @Test("Editing a finding's own line does not make it new")
    func editedLine() throws {
        let found = try added(
            before: ["A.swift": "x\nclass A {\ny\n"], [warning("A.swift:2")],
            after: ["A.swift": "x\nfinal class A {\ny\n"], [warning("A.swift:2")]
        )
        #expect(found.isEmpty)
    }

    @Test("The same line in another type is a new finding")
    func sameLineOtherType() throws {
        let found = try added(
            before: ["A.swift": "struct A {\nif model == nil {\n}\nstruct B {\n}\n"], [warning("A.swift:2")],
            after: ["A.swift": "struct A {\n}\nstruct B {\nif model == nil {\n}\n"], [warning("A.swift:4")]
        )
        #expect(found == ["A.swift:4"])
    }

    @Test("The same lines in another property of a type are a new finding")
    func sameLineOtherMember() throws {
        // Long enough that the diff keeps the block and moves the lines around it.
        let block = "if model == nil {\nmake()\nload()\n}\n"
        let found = try added(
            before: ["A.swift": "struct V {\nvar first: Int {\n\(block)}\nvar second: Int {\n}\n}\n"],
            [warning("A.swift:3")],
            after: ["A.swift": "struct V {\nvar first: Int {\n}\nvar second: Int {\n\(block)}\n}\n"],
            [warning("A.swift:5")]
        )
        #expect(found == ["A.swift:5"])
    }

    @Test("Renaming the function a finding is in does not make it new")
    func renamedMember() throws {
        let found = try added(
            before: ["A.swift": "struct V {\nfunc load() {\nif model == nil {\n}\n}\n}\n"],
            [warning("A.swift:3")],
            after: ["A.swift": "struct V {\nfunc reload() {\nif model == nil {\n}\n}\n}\n"],
            [warning("A.swift:3")]
        )
        #expect(found.isEmpty)
    }

    @Test("A finding partly fixed is not new because it is worded differently")
    func partlyFixed() throws {
        let found = try added(
            before: ["A.swift": "struct Home {\n"], [warning("A.swift:1", "Home refers to AlphaClient and BetaClient.")],
            after: ["A.swift": "struct Home {\n"], [warning("A.swift:1", "Home refers to BetaClient.")]
        )
        #expect(found.isEmpty)
    }

    @Test("A finding that names something new is new, added or swapped")
    func gotWorse() throws {
        for message in ["Home refers to AlphaClient and BetaClient.", "Home refers to BetaClient."] {
            let found = try added(
                before: ["A.swift": "struct Home {\n"], [warning("A.swift:1", "Home refers to AlphaClient.")],
                after: ["A.swift": "struct Home {\n"], [warning("A.swift:1", message)]
            )
            #expect(found == ["A.swift:1"], "\(message)")
        }
    }
}
