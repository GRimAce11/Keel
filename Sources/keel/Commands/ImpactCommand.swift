import ArgumentParser
import Foundation
import KeelKit

struct Impact: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "impact",
        abstract: "Say what a change to a type or a file can reach.",
        discussion: """
            Lists the project types that refer to it, each with how and the \
            first line that does, then the types that depend on those, the \
            features they belong to, the test files that name any of them, and \
            any `keel check` findings already in the file. References are \
            mentions in source, not calls observed at runtime.
            """
    )

    @Argument(help: "A type name, or a path to a Swift file.")
    var target: String

    @Option(name: .customLong("path"), help: "Project directory. Defaults to the working directory.")
    var path: String?

    @Option(name: .customLong("depth"), help: "How many levels of dependents to follow (1 is direct only).")
    var depth = 2

    @OptionGroup var platformOption: PlatformOption

    @Flag(name: .customLong("json"), help: "Emit JSON instead of text.")
    var json = false

    func run() throws {
        let model = try ProjectLoader.load(path, platform: try platformOption.resolved())
        let analysis = ImpactAnalysis(model: model, depth: depth)
        let result = analysis.analyse(target)

        if json {
            try ProjectLoader.printJSON(result)
        } else {
            print(analysis.text(for: result), terminator: "")
        }
        if result.targets.isEmpty { throw ExitCode.failure }
    }
}
