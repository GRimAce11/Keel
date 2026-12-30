import ArgumentParser
import Foundation
import KeelKit

struct Studio: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "studio",
        abstract: "Write an interactive architecture map as one HTML file.",
        discussion: """
            Draws the project's own types and how they refer to each other. \
            The page opens in any browser, with no server and no network. It \
            holds your type names and file paths, so share it only where you \
            would share the source.
            """
    )

    @Argument(help: "Project directory. Defaults to the working directory.")
    var path: String?

    @Option(name: .customLong("path"), help: "The same, as an option.")
    var pathOption: String?

    @OptionGroup var platformOption: PlatformOption

    @Option(name: .shortAndLong, help: "Where to write. Defaults to keel-map.html here.")
    var output = "keel-map.html"

    @Flag(name: .shortAndLong, help: "Overwrite a file Keel did not write.")
    var force = false

    func validate() throws {
        if path != nil && pathOption != nil {
            throw ValidationError("Give the project directory once.")
        }
    }

    func run() throws {
        let console = Console.shared
        let model = try ProjectLoader.load(pathOption ?? path, platform: try platformOption.resolved())
        if let unread = model.unread {
            console.warn(unread)
        }

        let map = StudioMap(model: model)
        let size = map.size
        guard size.types > 0 else {
            console.error("Keel found no types to draw in \(model.name).")
            throw ExitCode.failure
        }

        let destination = URL(fileURLWithPath: output)
        if !force, FileManager.default.fileExists(atPath: destination.path) {
            let existing = try? String(contentsOf: destination, encoding: .utf8)
            guard let existing, StudioMap.isGenerated(existing) else {
                console.error("\(output) already exists and was not written by Keel.")
                console.detail("Pass --force to overwrite it, or --output to write somewhere else.")
                throw ExitCode.failure
            }
        }

        do {
            try map.html().write(to: destination, atomically: true, encoding: .utf8)
        } catch let error as StudioMap.MapError {
            console.error(error.description)
            throw ExitCode.failure
        } catch {
            console.error("Could not write \(output): \(error.localizedDescription)")
            throw ExitCode.failure
        }

        console.success("Wrote \(output)")
        console.detail("\(size.types) types, \(size.links) links. Open it in a browser.")
        console.detail("It names your types and files: share it only where you would share the source.")
    }
}
