import Foundation
import Testing
@testable import KeelKit

/// Drives the real `keel` binary.
///
/// The CLI surface — exit codes, `--help`, how an unknown option is rejected —
/// is behaviour users depend on, and it lives in ArgumentParser rather than in
/// any type we could call directly. Launching the built executable is the only
/// way to test it honestly.
struct CLIRunner {

    struct Result {
        let exitCode: Int32
        let standardOutput: String
        let standardError: String

        var combinedOutput: String { standardOutput + standardError }
        var succeeded: Bool { exitCode == 0 }
    }

    /// The package root, derived from this file's own location.
    ///
    /// `Bundle.main` is not usable here: Swift Testing does not necessarily run
    /// inside an `.xctest` bundle, and when it does not, `Bundle.main` points
    /// at the toolchain's test runner rather than at the build products.
    static var packageRoot: URL {
        URL(fileURLWithPath: #filePath)      // Tests/KeelTests/CLITests.swift
            .deletingLastPathComponent()     // Tests/KeelTests
            .deletingLastPathComponent()     // Tests
            .deletingLastPathComponent()     // package root
    }

    /// Whether the binary under test reads iOS projects: on macOS it does, on
    /// Linux it reads Android only.
    static var hostReadsIOS: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    static var executable: URL {
        let buildDirectory = packageRoot.appendingPathComponent(".build")
        // Whichever configuration was built most recently is the one under test.
        let candidates = ["debug", "release"]
            .map { buildDirectory.appendingPathComponent($0).appendingPathComponent("keel") }
            .filter { FileManager.default.isExecutableFile(atPath: $0.path) }

        return candidates.max { left, right in
            modificationDate(of: left) < modificationDate(of: right)
        } ?? buildDirectory.appendingPathComponent("debug/keel")
    }

    private static func modificationDate(of url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? .distantPast
    }

    @discardableResult
    /// - Parameter environment: entries overlaid on the inherited environment.
    ///   Tests that touch the AI layer must point `XDG_CONFIG_HOME` somewhere
    ///   disposable — reading the real config could select, and then run, an
    ///   agent belonging to whoever is running the suite.
    /// - Parameter input: written to standard input, which is then closed.
    static func run(
        _ arguments: [String],
        environment: [String: String] = [:],
        input: String? = nil
    ) throws -> Result {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments

        let inPipe = Pipe()
        if input != nil { process.standardInput = inPipe }

        if !environment.isEmpty {
            var merged = ProcessInfo.processInfo.environment
            merged.merge(environment) { _, new in new }
            process.environment = merged
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()
        if let input {
            inPipe.fileHandleForWriting.write(Data(input.utf8))
            try inPipe.fileHandleForWriting.close()
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return Result(
            exitCode: process.terminationStatus,
            standardOutput: String(decoding: outData, as: UTF8.self),
            standardError: String(decoding: errData, as: UTF8.self)
        )
    }
}

@Suite("CLI")
struct CLITests {

    @Test("The binary was built and is executable")
    func binaryExists() {
        #expect(FileManager.default.isExecutableFile(atPath: CLIRunner.executable.path))
    }

    @Test("--version reports the package version")
    func reportsVersion() throws {
        let result = try CLIRunner.run(["--version"])
        #expect(result.succeeded)
        #expect(result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines) == KeelVersion.current)
    }

    @Test("--help lists every command")
    func helpListsCommands() throws {
        let result = try CLIRunner.run(["--help"])
        #expect(result.succeeded)

        // Every command is advertised from the first release, so `--help`
        // describes the whole tool rather than only the finished parts.
        for command in ["new", "document", "inspect", "context", "where", "impact", "mcp", "check", "doctor", "ai"] {
            #expect(result.combinedOutput.contains(command), "help should mention \(command)")
        }
    }

    @Test("Running with no arguments prints help rather than failing silently")
    func noArgumentsShowsHelp() throws {
        let result = try CLIRunner.run([])
        #expect(result.combinedOutput.contains("USAGE"))
    }

    @Test("An unknown command is rejected")
    func rejectsUnknownCommand() throws {
        let result = try CLIRunner.run(["frobnicate"])
        #expect(result.succeeded == false)
    }

    @Test("An unknown option is rejected")
    func rejectsUnknownOption() throws {
        let result = try CLIRunner.run(["new", "MyApp", "--not-a-real-option"])
        #expect(result.succeeded == false)
        #expect(result.combinedOutput.lowercased().contains("unknown"))
    }

    @Test(
        "Every command is implemented",
        arguments: ["new", "document", "inspect", "context", "where", "impact", "mcp", "check", "doctor", "ai"]
    )
    func noCommandClaimsToBeUnimplemented(command: String) throws {
        // The Unimplemented helper is gone. This is what stops it coming back
        // as a stub that exits zero having done nothing.
        let result = try CLIRunner.run([command, "--help"])
        #expect(result.succeeded)
        #expect(!result.combinedOutput.contains("not implemented"))
    }

    /// An empty directory of our own.
    ///
    /// Passing NSTemporaryDirectory() itself made these tests depend on
    /// whatever else happened to be in /tmp — a stray .xcodeproj left by
    /// anything at all changed the answer.
    private func emptyDirectory() throws -> String {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    @Test("check and doctor read a real project", .enabled(if: CLIRunner.hostReadsIOS, "The binary reads iOS projects on macOS only"))
    func checkAndDoctorRun() throws {
        let empty = try emptyDirectory()
        defer { try? FileManager.default.removeItem(atPath: empty) }
        let check = try CLIRunner.run(["check", empty])
        #expect(check.succeeded == false)
        #expect(check.combinedOutput.contains("No .xcodeproj"))

        // doctor works with no project at all, because "is this machine ready"
        // is a fair question to ask anywhere.
        let doctor = try CLIRunner.run(["doctor", empty])
        #expect(doctor.combinedOutput.contains("Toolchain"))
    }

    // MARK: - Every command, on a real project

    @Test("Every command and flag runs on a generated project", .enabled(if: CLIRunner.hostReadsIOS, "The binary reads iOS projects on macOS only"))
    func everySurfaceRuns() throws {
        // The release check in one test. Each of these is a surface somebody
        // could have in a script, and a flag that stopped parsing would
        // otherwise only be found by a user.
        let console = Console(useColor: false)
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destination) }

        let outcome = try ProjectGenerator(
            configuration: ProjectConfiguration(
                name: try ProjectName("Probe"),
                bundleIdentifierPrefix: "com.acme",
                components: Set(Component.allCases)
            ),
            console: console
        ).generate(in: destination, initializeGit: false)
        let path = outcome.projectDirectory.path

        let surfaces: [[String]] = [
            ["inspect", path],
            ["inspect", path, "--json"],
            ["inspect", path, "--graph"],
            ["inspect", path, "--graph", "--json"],
            ["inspect", path, "--relationships"],
            ["inspect", path, "--dependencies"],
            ["context", path],
            ["context", path, "--concerns", "0"],
            ["where", "APIClient", "--path", path],
            ["where", "APIClient", "AppContainer", "--path", path, "--json"],
            ["impact", "APIClient", "--path", path],
            ["impact", "APIClient", "--path", path, "--depth", "1", "--json"],
            ["check", path],
            ["check", path, "--strict"],
            ["check", path, "--explain"],
            ["check", path, "--json"],
            ["check", path, "--github"],
            ["check", path, "--interactive"],
            ["explore", path],
            ["document", path, "--stdout"],
            ["document", path, "--stdout", "--no-ai"],
            ["document", path, "--show-prompt"],
            ["doctor", path],
        ]

        for arguments in surfaces {
            let result = try CLIRunner.run(arguments)
            #expect(result.succeeded, "`keel \(arguments.joined(separator: " "))` exited \(result.exitCode)")
        }
    }

    @Test("Off macOS, an iOS project is refused with a reason, as are --platform ios and keel new",
          .enabled(if: !CLIRunner.hostReadsIOS))
    func linuxReadsAndroidOnly() throws {
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-linux-\(UUID().uuidString)")
        let project = destination.appendingPathComponent("Shop.xcodeproj")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destination) }
        try "// !$*UTF8*$!\n{ objectVersion = 77; objects = { }; rootObject = X; }\n"
            .write(to: project.appendingPathComponent("project.pbxproj"), atomically: true, encoding: .utf8)

        let ios = try CLIRunner.run(["context", destination.path])
        #expect(!ios.succeeded)
        #expect(ios.combinedOutput.contains("iOS projects are read on macOS"))

        let flag = try CLIRunner.run(["context", destination.path, "--platform", "ios"])
        #expect(!flag.succeeded)
        #expect(flag.combinedOutput.contains("needs macOS"))

        let new = try CLIRunner.run(["new", "Probe", "--yes", "--platform", "ios"])
        #expect(!new.succeeded)
        #expect(new.combinedOutput.contains("need macOS"))
    }

    @Test("mcp answers over stdin and stdout, and exits when stdin closes")
    func servesMCP() throws {
        let input = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
        ].joined(separator: "\n") + "\n"
        let result = try CLIRunner.run(["mcp"], input: input)

        #expect(result.succeeded)
        let lines = result.standardOutput.split(separator: "\n")
        // Two requests, two responses; the notification gets none, and
        // nothing else may reach standard output.
        #expect(lines.count == 2)
        #expect(lines.allSatisfy { $0.hasPrefix("{") })
        #expect(lines.last?.contains("keel_impact") == true)
    }

    @Test("A rule's rationale is printed once, however many times it fires", .enabled(if: CLIRunner.hostReadsIOS, "The binary reads iOS projects on macOS only"))
    func explainsEachRuleOnce() throws {
        // The thing `check` is for is an inherited codebase with forty
        // findings. Reprinting the same paragraph forty times is how a report
        // that long stops being read at all.
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-repeat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destination) }

        let outcome = try ProjectGenerator(
            configuration: ProjectConfiguration(
                name: try ProjectName("Probe"),
                bundleIdentifierPrefix: "com.acme",
                components: Set(Component.allCases)
            ),
            console: Console(useColor: false)
        ).generate(in: destination, initializeGit: false)
        let root = outcome.projectDirectory

        // Four screens, each holding the network: one rule, four findings.
        for name in ["Alpha", "Beta", "Gamma", "Delta"] {
            try """
                import SwiftUI

                struct \(name)View: View {
                    let client: APIClient
                    var body: some View { Text("\(name)") }
                }

                """.write(
                    to: root.appendingPathComponent(
                        "Probe/Features/Articles/Presentation/\(name)View.swift"
                    ),
                    atomically: true,
                    encoding: .utf8
                )
        }

        let result = try CLIRunner.run(["check", root.path])

        // Compared with the line breaks taken out, because the report wraps
        // the paragraph and the rule wraps it somewhere else.
        func flattened(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let output = flattened(result.standardOutput)
        let rationale = flattened(
            try #require(CheckRules.rule("view-reaches-networking")?.explanation)
        )

        func occurrences(of needle: String) -> Int {
            output.components(separatedBy: needle).count - 1
        }

        // Four findings, and the paragraph behind them printed once.
        #expect(occurrences(of: "[view-reaches-networking]") == 4)
        #expect(occurrences(of: rationale) == 1, "the rationale was printed more than once")
    }

    @Test("JSON output stays machine-readable and free of interactive noise", .enabled(if: CLIRunner.hostReadsIOS, "The binary reads iOS projects on macOS only"))
    func jsonStaysClean() throws {
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-json-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destination) }

        let outcome = try ProjectGenerator(
            configuration: ProjectConfiguration(
                name: try ProjectName("Probe"),
                bundleIdentifierPrefix: "com.acme",
                components: Set(Component.allCases)
            ),
            console: Console(useColor: false)
        ).generate(in: destination, initializeGit: false)
        let path = outcome.projectDirectory.path

        for arguments in [["inspect", path, "--json"],
                          ["inspect", path, "--graph", "--json"],
                          ["check", path, "--json"]] {
            let result = try CLIRunner.run(arguments)
            let data = Data(result.standardOutput.utf8)

            #expect(throws: Never.self, "`\(arguments.joined(separator: " "))` did not emit JSON") {
                _ = try JSONSerialization.jsonObject(with: data)
            }
            // No prompts, no colour, no headings leaking into a pipe.
            #expect(!result.standardOutput.contains("\u{001B}["))
            #expect(!result.standardOutput.contains("?"))
        }
    }

    @Test("Interactive flags fall through to the report when there is no terminal", .enabled(if: CLIRunner.hostReadsIOS, "The binary reads iOS projects on macOS only"))
    func interactiveIsSafeInAPipe() throws {
        // A stray `--interactive` in CI must not wait for somebody who is not
        // there. The test harness gives the binary a pipe, which is the case.
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-tty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destination) }

        let outcome = try ProjectGenerator(
            configuration: ProjectConfiguration(
                name: try ProjectName("Probe"),
                bundleIdentifierPrefix: "com.acme",
                components: []
            ),
            console: Console(useColor: false)
        ).generate(in: destination, initializeGit: false)
        let path = outcome.projectDirectory.path

        let check = try CLIRunner.run(["check", path, "--interactive"])
        #expect(check.combinedOutput.contains("Summary"))

        let explore = try CLIRunner.run(["explore", path])
        #expect(explore.succeeded)
        #expect(explore.combinedOutput.contains("No terminal to ask questions in"))
    }

    @Test("ai reports what is installed without running any of it")
    func aiListsWithoutInvoking() throws {
        let result = try CLIRunner.run(["ai"])
        #expect(result.succeeded)
        #expect(result.combinedOutput.contains("Selection"))
        // It is implemented now, so it must not claim otherwise.
        #expect(!result.combinedOutput.contains("not implemented"))
    }

    @Test("ai rejects an agent it does not recognise")
    func aiRejectsUnknownAgent() throws {
        let result = try CLIRunner.run(["ai", "use", "frobnicate"])
        #expect(result.succeeded == false)
        #expect(result.combinedOutput.contains("does not recognise"))
    }

    @Test("document explains itself when there is no project to read")
    func documentReportsMissingProject() throws {
        let empty = try emptyDirectory()
        defer { try? FileManager.default.removeItem(atPath: empty) }
        let result = try CLIRunner.run(["document", empty])
        #expect(result.succeeded == false)
        #expect(result.combinedOutput.contains("No .xcodeproj"))
        // It is implemented now, so it must not claim otherwise.
        #expect(!result.combinedOutput.contains("not implemented"))
    }

    @Test("inspect explains itself when there is no project to read")
    func inspectReportsMissingProject() throws {
        // Run somewhere that definitely holds no Xcode project.
        let empty = try emptyDirectory()
        defer { try? FileManager.default.removeItem(atPath: empty) }
        let result = try CLIRunner.run(["inspect", empty])
        #expect(result.succeeded == false)
        #expect(result.combinedOutput.contains("No .xcodeproj"))
        // It is implemented now, so it must not claim otherwise.
        #expect(!result.combinedOutput.contains("not implemented"))
    }
}

@Suite("KeelVersion")
struct KeelVersionTests {

    @Test("Version is a three-part semantic version")
    func versionIsSemantic() {
        let parts = KeelVersion.current.split(separator: ".")
        #expect(parts.count == 3)
        #expect(parts.allSatisfy { Int($0) != nil })
    }
}
