import ArgumentParser
import Foundation
import KeelKit

struct Report: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "report",
        abstract: "Write a bug report for a false alarm, without your code's names.",
        discussion: """
            Prints a short report to paste into an issue: the Keel version, the \
            rule, and the shape of the flagged code with your names replaced. \
            Nothing is sent anywhere. Read it before you paste it.
            """
    )

    @Argument(help: "The rule in brackets under the finding, such as `layer-inversion`.")
    var rule: String

    @Argument(help: "Project directory. Defaults to the working directory.")
    var path: String?

    @Option(name: .customLong("at"), help: "Which finding, by the `file:line` that `check` printed. Defaults to the first.")
    var at: String?

    @OptionGroup var platformOption: PlatformOption

    func run() throws {
        let console = Console.shared
        let root = URL(fileURLWithPath: path ?? FileManager.default.currentDirectoryPath)

        let model: ProjectModel
        do {
            model = try ProjectScanner(root: root, platform: try platformOption.resolved()).scan()
        } catch let error as ProjectScanner.ScanError {
            console.error(error.description)
            throw ExitCode.failure
        }

        let found = ProjectChecker(model: model).check().filter { $0.rule == rule }
        guard let diagnostic = found.first(where: { at == nil || $0.location == at }) else {
            console.error("`keel check` has no \(rule) finding\(at.map { " at \($0)" } ?? "") here.")
            throw ExitCode.failure
        }
        print(FalseAlarmReport(model: model, diagnostic: diagnostic).text(), terminator: "")
    }
}
