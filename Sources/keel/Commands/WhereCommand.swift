import ArgumentParser
import Foundation
import KeelKit

struct Where: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "where",
        abstract: "Say where a type is declared, and what it is, without opening the file.",
        discussion: """
            Prints each type's file and line, its kind and role, the feature \
            and layer it sits in, its attributes and conformances, where it is \
            extended, and which project types use it and are used by it. A \
            nested `Outer.Inner` is found by `Inner`. Several names can be \
            asked at once. Exits non-zero when a name matches nothing.
            """
    )

    @Argument(help: "One or more type names.")
    var names: [String]

    @Option(name: .customLong("path"), help: "Project directory. Defaults to the working directory.")
    var path: String?

    @OptionGroup var platformOption: PlatformOption

    @Flag(name: .customLong("json"), help: "Emit JSON instead of text.")
    var json = false

    func run() throws {
        let model = try ProjectLoader.load(path, platform: try platformOption.resolved())
        let lookup = SymbolLookup(model: model)
        let results = names.map(lookup.find)

        if json {
            try ProjectLoader.printJSON(results)
        } else {
            print(lookup.text(for: results), terminator: "")
        }
        if results.contains(where: { $0.matches.isEmpty }) { throw ExitCode.failure }
    }
}
