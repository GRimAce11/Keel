import ArgumentParser
import Foundation
import KeelKit

struct MCP: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Serve Keel's queries to a coding agent over the Model Context Protocol.",
        discussion: """
            Speaks MCP over standard input and output, for an agent to start \
            and talk to. It offers keel_context, keel_where, keel_impact and \
            keel_check as tools, all read-only, and keeps each project's \
            analysis in memory until a Swift file or the Xcode project \
            changes. To add it to Claude Code:

              claude mcp add keel -- keel mcp

            Tool calls without a `path` read the directory the server was \
            started in, or the one given here.
            """
    )

    @Option(name: .customLong("path"), help: "Project directory for tool calls that give none. Defaults to the working directory.")
    var path: String?

    @OptionGroup var platformOption: PlatformOption

    func run() throws {
        let directory = URL(fileURLWithPath: path ?? FileManager.default.currentDirectoryPath)
        let server = MCPServer(workingDirectory: directory, platform: try platformOption.resolved(), readsIOS: HostPlatforms.readsIOS)

        // Standard output is the protocol's. Anything else Keel would say goes
        // to standard error, which a client shows as a log, if at all.
        FileHandle.standardError.write(Data("keel \(KeelVersion.current) MCP server, reading \(directory.path)\n".utf8))

        while let line = readLine(strippingNewline: true) {
            guard let response = server.handle(line) else { continue }
            FileHandle.standardOutput.write(Data((response + "\n").utf8))
        }
    }
}
