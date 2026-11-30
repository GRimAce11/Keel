import ArgumentParser
import Foundation
import KeelKit

struct Context: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "context",
        abstract: "Print a one-screen brief of a project, for a coding agent to read first.",
        discussion: """
            What `keel document` writes into PROJECT.md, cut to fit a context \
            window: the architecture and what each finding rests on, the \
            layout, the rules the project follows, and what `keel check` \
            objects to, counted by rule. Plain text on standard output; it \
            writes nothing. No build, no network, no AI.
            """
    )

    @Argument(help: "Project directory. Defaults to the working directory.")
    var path: String?

    @OptionGroup var platformOption: PlatformOption

    @Option(name: .customLong("concerns"), help: "How many check warnings to list with their file and line. Errors are always listed.")
    var concerns = 10

    @Flag(name: .customLong("no-baseline"), help: "Count every finding, ignoring any baseline.")
    var noBaseline = false

    func run() throws {
        let root = URL(fileURLWithPath: path ?? FileManager.default.currentDirectoryPath)

        let model: ProjectModel
        do {
            model = try ProjectScanner(root: root, platform: try platformOption.resolved()).scan()
        } catch let error as ProjectScanner.ScanError {
            Console.shared.error(error.description)
            throw ExitCode.failure
        }

        let baseline = noBaseline ? nil : CheckBaseline.load(from: root)
        // `print`, not the console: an agent reads this through a pipe, and the
        // brief has to be the same bytes whether or not a terminal is attached.
        print(AgentBrief(model: model, baseline: baseline, concernLimit: concerns).text(), terminator: "")
    }
}
