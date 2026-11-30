import Foundation
import Testing
@testable import KeelKit

/// The server is tested a line at a time, through `handle(_:)`, which is all
/// the stdio transport does with it.
@Suite("MCP server")
struct MCPServerTests {

    private static let console = Console(useColor: false)

    /// A generated project in a folder the test removes when it is done.
    private static func project() throws -> (root: URL, cleanup: () -> Void) {
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("keel-mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let configuration = ProjectConfiguration(
            name: try ProjectName("Probe"),
            bundleIdentifierPrefix: "com.acme",
            components: Set(Component.allCases)
        )
        let outcome = try ProjectGenerator(configuration: configuration, console: console)
            .generate(in: destination, initializeGit: false)
        return (outcome.projectDirectory, { try? FileManager.default.removeItem(at: destination) })
    }

    private func send(_ server: MCPServer, _ message: JSONValue) throws -> JSONValue? {
        let line = String(decoding: try JSONEncoder().encode(message), as: UTF8.self)
        return try server.handle(line).map { try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
    }

    private func call(_ server: MCPServer, _ tool: String, _ arguments: JSONValue = [:], id: Int = 9) throws -> (text: String, isError: Bool) {
        let response = try #require(try send(server, [
            "jsonrpc": "2.0", "id": .int(id), "method": "tools/call",
            "params": ["name": .string(tool), "arguments": arguments],
        ]))
        let result = try #require(response["result"])
        let text = try #require(result["content"]?.array?.first?["text"]?.string)
        return (text, result["isError"]?.bool ?? false)
    }

    // MARK: - Protocol

    @Test("initialize returns the requested version, the tools capability and instructions")
    func initializes() throws {
        let server = MCPServer(workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        let response = try #require(try send(server, [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2025-03-26", "capabilities": [:], "clientInfo": ["name": "t", "version": "0"]],
        ]))
        #expect(response["id"] == 1)
        #expect(response["result"]?["protocolVersion"]?.string == "2025-03-26")
        #expect(response["result"]?["capabilities"]?["tools"] != nil)
        #expect(response["result"]?["serverInfo"]?["version"]?.string == KeelVersion.current)
        #expect(response["result"]?["instructions"]?.string?.contains("keel_context") == true)
    }

    @Test("An unknown protocol version is answered with the newest one")
    func offersTheNewestVersion() throws {
        let server = MCPServer(workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        let response = try send(server, ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "1999-01-01"]])
        #expect(response?["result"]?["protocolVersion"]?.string == MCPServer.protocolVersions[0])
    }

    @Test("Notifications are never answered, known or not")
    func ignoresNotifications() {
        let server = MCPServer(workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        #expect(server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(server.handle(#"{"jsonrpc":"2.0","method":"notifications/whatever"}"#) == nil)
        #expect(server.handle("   ") == nil)
    }

    @Test("Ids come back exactly as sent, string or integer")
    func echoesIds() throws {
        let server = MCPServer(workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        #expect(try send(server, ["jsonrpc": "2.0", "id": "abc", "method": "ping"])?["id"] == "abc")
        let raw = try #require(server.handle(#"{"jsonrpc":"2.0","id":7,"method":"ping"}"#))
        #expect(raw.contains(#""id":7"#))
        #expect(!raw.contains("\n"))
    }

    @Test("Protocol errors use the JSON-RPC codes")
    func reportsErrors() throws {
        let server = MCPServer(workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        let parse = try JSONDecoder().decode(JSONValue.self, from: Data(try #require(server.handle("{nope")).utf8))
        #expect(parse["error"]?["code"] == -32700)
        #expect(try send(server, ["jsonrpc": "2.0", "id": 1, "method": "resources/list"])?["error"]?["code"] == -32601)
        #expect(try send(server, ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "nope"]])?["error"]?["code"] == -32602)
    }

    @Test("tools/list offers the four read-only tools, each with an object schema")
    func listsTools() throws {
        let server = MCPServer(workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory()))
        let tools = try #require(try send(server, ["jsonrpc": "2.0", "id": 1, "method": "tools/list"])?["result"]?["tools"]?.array)

        #expect(Set(tools.compactMap { $0["name"]?.string }) == MCPServer.toolNames)
        for tool in tools {
            #expect(tool["inputSchema"]?["type"]?.string == "object")
            #expect(tool["annotations"]?["readOnlyHint"]?.bool == true)
            #expect((tool["description"]?.string?.count ?? 0) > 40)
        }
    }

    // MARK: - Tools

    @Test("Each tool answers with what its command prints")
    func toolsMatchCommands() throws {
        let (root, cleanup) = try Self.project()
        defer { cleanup() }
        let server = MCPServer(workingDirectory: root)
        let model = try ProjectScanner(root: root).scan()

        #expect(try call(server, "keel_context").text == AgentBrief(model: model, baseline: CheckBaseline.load(from: root)).text())

        let lookup = SymbolLookup(model: model)
        #expect(try call(server, "keel_where", ["names": ["APIClient"]]).text == lookup.text(for: [lookup.find("APIClient")]))

        let impact = ImpactAnalysis(model: model, depth: 1)
        #expect(try call(server, "keel_impact", ["target": "APIClient", "depth": 1]).text == impact.text(for: impact.analyse("APIClient")))

        let check = try call(server, "keel_check")
        #expect(!check.isError)
        #expect(check.text.contains("error"))
    }

    @Test("Bad arguments are tool errors the agent can read, not protocol failures")
    func reportsBadArguments() throws {
        let (root, cleanup) = try Self.project()
        defer { cleanup() }
        let server = MCPServer(workingDirectory: root)

        #expect(try call(server, "keel_where", ["names": []]).isError)
        #expect(try call(server, "keel_impact", [:]).isError)

        let missing = try call(server, "keel_context", ["path": "/definitely/not/a/project"])
        #expect(missing.isError)
    }

    @Test("A project is scanned once, and again only after a source file changes")
    func cachesTheModel() throws {
        let (root, cleanup) = try Self.project()
        defer { cleanup() }
        let server = MCPServer(workingDirectory: root)

        _ = try call(server, "keel_where", ["names": ["APIClient"]])
        _ = try call(server, "keel_impact", ["target": "APIClient"])
        _ = try call(server, "keel_context")
        #expect(server.scanCount == 1)

        // A new type the agent just wrote must be found on the next call.
        let file = root.appendingPathComponent("Probe/Core/Added.swift")
        try "struct JustAdded {}\n".write(to: file, atomically: true, encoding: .utf8)
        let found = try call(server, "keel_where", ["names": ["JustAdded"]])
        #expect(server.scanCount == 2)
        #expect(found.text.contains("Probe/Core/Added.swift:1"))
    }

    @Test("A relative path is read against the server's directory")
    func resolvesRelativePaths() throws {
        let (root, cleanup) = try Self.project()
        defer { cleanup() }
        let server = MCPServer(workingDirectory: root.deletingLastPathComponent())

        let result = try call(server, "keel_where", ["names": ["APIClient"], "path": .string(root.lastPathComponent)])
        #expect(!result.isError)
        #expect(result.text.contains("APIClient"))
    }
}
