import Foundation

/// Keel's queries as Model Context Protocol tools, so a coding agent can call
/// them directly instead of running a shell command and reading its output.
///
/// The transport is the protocol's stdio one: one JSON-RPC message per line in,
/// one per line out. `handle(_:)` is the whole of it, a line in and a line (or
/// nothing, for a notification) out, which is what lets it be tested without a
/// process. Nothing else may be written to standard output; that stream belongs
/// to the protocol.
///
/// What a server adds over the commands is memory. Scanning a 281-file app
/// takes a couple of seconds; an agent asking five questions in a task would
/// pay that five times. The server keeps each project's model and rescans only
/// when a Swift file or the Xcode project changes, so the second question costs
/// only the answer.
///
/// Every tool is read-only and none of them runs an agent: the server exposes
/// what static analysis found, under the same rules as the commands.
public final class MCPServer {

    /// Newest first. A client asking for one of these gets it back; any other
    /// gets the newest, which the protocol lets it accept or refuse.
    public static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private let workingDirectory: URL
    private var cache: [String: (fingerprint: ProjectFingerprint, model: ProjectModel)] = [:]
    /// The platform for calls that do not name one, from `keel mcp --platform`.
    private let defaultPlatform: Platform?

    /// How many times a project was scanned, rather than answered from memory.
    /// Exposed for tests; the point of the server is that this stays low.
    public private(set) var scanCount = 0

    /// - Parameter workingDirectory: where a tool call without `path` looks.
    ///   An MCP client starts the server in the project it is working on.
    /// False on a host that reads Android only (the Linux build).
    private let readsIOS: Bool

    public init(workingDirectory: URL, platform: Platform? = nil, readsIOS: Bool = true) {
        self.workingDirectory = workingDirectory
        self.defaultPlatform = platform
        self.readsIOS = readsIOS
    }

    // MARK: - Messages

    /// One line of JSON-RPC in, the line to send back out, or nil when the
    /// message was a notification and nothing is owed.
    public func handle(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        guard let message = try? JSONDecoder().decode(JSONValue.self, from: Data(trimmed.utf8)),
              case .object = message else {
            return encode(Self.error(id: .null, code: -32700, message: "Parse error"))
        }

        let id = message["id"]
        guard let method = message["method"]?.string else {
            // A response to something Keel never asks, or a malformed request.
            return id.map { encode(Self.error(id: $0, code: -32600, message: "Invalid request")) }
        }

        // Notifications carry no id and are never answered, even when unknown.
        guard let id else { return nil }

        let params = message["params"] ?? .object([:])
        switch method {
        case "initialize":
            return encode(Self.result(id: id, initialize(params)))
        case "ping":
            return encode(Self.result(id: id, .object([:])))
        case "tools/list":
            return encode(Self.result(id: id, ["tools": .array(Self.tools)]))
        case "tools/call":
            guard let name = params["name"]?.string else {
                return encode(Self.error(id: id, code: -32602, message: "tools/call needs a tool name"))
            }
            guard Self.toolNames.contains(name) else {
                return encode(Self.error(id: id, code: -32602, message: "Unknown tool: \(name)"))
            }
            return encode(Self.result(id: id, call(name, arguments: params["arguments"] ?? .object([:]))))
        default:
            return encode(Self.error(id: id, code: -32601, message: "Method not found: \(method)"))
        }
    }

    private func initialize(_ params: JSONValue) -> JSONValue {
        let requested = params["protocolVersion"]?.string
        let version = requested.flatMap { Self.protocolVersions.contains($0) ? $0 : nil }
            ?? Self.protocolVersions[0]
        return [
            "protocolVersion": .string(version),
            "capabilities": ["tools": .object([:])],
            "serverInfo": ["name": "keel", "version": .string(KeelVersion.current)],
            "instructions": """
                Keel reads an iOS or Android project's files and answers from static analysis: no build, no \
                network, no AI. Call keel_context once at the start of work on a project and follow \
                its rules. Then use keel_where instead of searching for a type and reading its file, \
                and keel_impact before changing a type or file. keel_check lists every finding. \
                All tools are read-only. `path` defaults to the directory the server started in.
                """,
        ]
    }

    // MARK: - Tools

    static let toolNames: Set<String> = ["keel_context", "keel_where", "keel_impact", "keel_check"]

    private static let pathProperty: JSONValue = [
        "type": "string",
        "description": "The folder holding the .xcodeproj, Package.swift or settings.gradle. Defaults to the server's working directory.",
    ]

    private static let platformProperty: JSONValue = [
        "type": "string",
        "enum": ["ios", "android"],
        "description": "Only where a folder holds both an iOS and an Android project. Otherwise found automatically.",
    ]

    static let tools: [JSONValue] = [
        [
            "name": "keel_context",
            "description": """
                One-screen brief of an iOS or Android project: architecture and what each finding rests on, \
                modules and features, where to start reading, the rules, conventions and prohibitions \
                the project follows, packages, and what `keel check` objects to. Read it once before \
                the first edit, instead of opening files or PROJECT.md.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "path": pathProperty,
                    "platform": platformProperty,
                    "concerns": ["type": "integer", "description": "Warnings to list with file and line (default 10). Errors are always listed."],
                ],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "keel_where",
            "description": """
                Where one or more types are declared (file:line), with kind, role, feature and layer, \
                attributes, conformances, extensions, and which project types use them and which they \
                use. Use it instead of searching for a type and reading its file. Unknown names get \
                near-spelling suggestions.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "names": ["type": "array", "items": ["type": "string"], "description": "Type names. `Inner` also finds `Outer.Inner`."],
                    "path": pathProperty,
                    "platform": platformProperty,
                ],
                "required": ["names"],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "keel_impact",
            "description": """
                What a change to a type or Swift file can reach: every project type that refers to it, \
                with how and the first line that does; the types depending on those; types that hold a \
                protocol it conforms to; the features affected; the test files that name any of them, \
                to run after the change; files that write the name where nothing was matched, to \
                check by hand; and check findings already in its file. Call it before \
                editing a type others use. References are mentions in source, not runtime calls.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "target": ["type": "string", "description": "A type name, or a path to a Swift file."],
                    "depth": ["type": "integer", "description": "Levels of dependents to follow; 1 is direct only (default 2)."],
                    "path": pathProperty,
                    "platform": platformProperty,
                ],
                "required": ["target"],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "keel_check",
            "description": """
                Every place the project breaks its own architecture rules, with file:line. Errors are \
                structural facts; warnings rest on naming or on what syntax cannot see. Honours the \
                project's check baseline. Use it after a change to see whether you made anything worse.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "path": pathProperty,
                    "platform": platformProperty,
                    "limit": ["type": "integer", "description": "Most findings to list (default 100)."],
                    "explain": ["type": "boolean", "description": "Add why each finding exists (default false)."],
                ],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
    ]

    private func call(_ name: String, arguments: JSONValue) -> JSONValue {
        let root = projectRoot(arguments["path"]?.string)
        let model: ProjectModel
        do {
            var platform = arguments["platform"]?.string.flatMap(Platform.init(rawValue:)) ?? defaultPlatform
            if !readsIOS {
                if platform == .iOS {
                    return Self.toolResult("Reading iOS projects needs macOS. This Keel runs on Linux and reads Android projects.", isError: true)
                }
                platform = .android
            }
            model = try self.model(at: root, platform: platform)
        } catch let error as ProjectScanner.ScanError {
            return Self.toolResult(error.description, isError: true)
        } catch {
            return Self.toolResult("Keel could not read \(root.path): \(error.localizedDescription)", isError: true)
        }

        switch name {
        case "keel_context":
            let brief = AgentBrief(
                model: model,
                baseline: CheckBaseline.load(from: root),
                concernLimit: arguments["concerns"]?.int ?? 10
            )
            return Self.toolResult(brief.text())

        case "keel_where":
            let names = arguments["names"]?.array?.compactMap(\.string)
                ?? arguments["names"]?.string.map { [$0] } ?? []
            guard !names.isEmpty else { return Self.toolResult("keel_where needs at least one name in `names`.", isError: true) }
            let lookup = SymbolLookup(model: model)
            return Self.toolResult(lookup.text(for: names.map(lookup.find)))

        case "keel_impact":
            guard let target = arguments["target"]?.string, !target.isEmpty else {
                return Self.toolResult("keel_impact needs a `target`: a type name or a Swift file.", isError: true)
            }
            let analysis = ImpactAnalysis(model: model, depth: arguments["depth"]?.int ?? 2)
            return Self.toolResult(analysis.text(for: analysis.analyse(target)))

        default: // keel_check
            return Self.toolResult(checkText(
                model: model,
                baseline: CheckBaseline.load(from: root),
                limit: max(1, arguments["limit"]?.int ?? 100),
                explain: arguments["explain"]?.bool ?? false
            ))
        }
    }

    private func checkText(model: ProjectModel, baseline: CheckBaseline?, limit: Int, explain: Bool) -> String {
        let (everything, ignored) = ProjectChecker(model: model).checkCountingIgnored()
        let outcome = baseline?.apply(to: everything)
        let findings = (outcome?.remaining ?? everything).ordered()

        var lines = ["\(Prose.count(findings.errors.count, "error")), \(Prose.count(findings.warnings.count, "warning"))"
            + ((outcome?.accepted ?? 0) > 0 ? ", \(outcome!.accepted) more accepted by the baseline" : "")
            + (ignored > 0 ? ", \(ignored) ignored by comments" : "")]
        if let unread = model.unread { lines.append(unread) }
        var explained = Set<String>()
        for finding in findings.prefix(limit) {
            let place = finding.location.map { "\($0)  " } ?? ""
            lines.append("\(finding.severity.displayName)  \(place)\(finding.message)  [\(finding.rule)]")
            // Once per rule, as `keel check --explain` does: the same paragraph
            // forty times is how a long report stops being read.
            if explain, let detail = finding.detail, explained.insert(finding.rule).inserted {
                lines.append("  " + detail.replacingOccurrences(of: "\n", with: " "))
            }
        }
        if findings.count > limit {
            lines.append("… and \(findings.count - limit) more. Raise `limit` to see them.")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Projects

    private func projectRoot(_ path: String?) -> URL {
        guard let path, !path.isEmpty else { return workingDirectory }
        let expanded = (path as NSString).expandingTildeInPath
        return expanded.hasPrefix("/")
            ? URL(fileURLWithPath: expanded)
            : workingDirectory.appendingPathComponent(expanded)
    }

    /// The scanned model, from memory while nothing it was read from changed.
    func model(at root: URL, platform: Platform? = nil) throws -> ProjectModel {
        let key = root.standardizedFileURL.path + "#" + (platform?.rawValue ?? "auto")
        let fingerprint = ProjectFingerprint(root: root.standardizedFileURL)
        if let cached = cache[key], cached.fingerprint == fingerprint {
            return cached.model
        }
        let model = try ProjectScanner(root: root, platform: platform).scan()
        scanCount += 1
        cache[key] = (fingerprint, model)
        return model
    }

    // MARK: - JSON-RPC

    static func result(id: JSONValue, _ result: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func error(id: JSONValue, code: Int, message: String) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "error": ["code": .int(code), "message": .string(message)]]
    }

    static func toolResult(_ text: String, isError: Bool = false) -> JSONValue {
        ["content": [["type": "text", "text": .string(text)]], "isError": .bool(isError)]
    }

    private func encode(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        // One line per message is the transport; sorted keys keep it stable.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else {
            return #"{"error":{"code":-32603,"message":"Internal error"},"id":null,"jsonrpc":"2.0"}"#
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// What a project's model was read from, cheaply enough to compare on every
/// call: each Swift file and Xcode project's path, size and modification time.
///
/// Folders that hold build output or vendored code are skipped. They are not
/// the project's own source, and walking `DerivedData` would cost more than the
/// rescan it is meant to avoid.
struct ProjectFingerprint: Equatable {
    let files: Int
    let digest: Int

    static let skipped: Set<String> = [".build", "DerivedData", "Pods", "Carthage", "node_modules", ".git", ".swiftpm"]

    init(root: URL) {
        var files = 0
        var hasher = Hasher()
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey]
        let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )
        var entries: [(String, Int, Double)] = []
        while let url = enumerator?.nextObject() as? URL {
            let name = url.lastPathComponent
            if Self.skipped.contains(name) {
                enumerator?.skipDescendants()
                continue
            }
            // `.xcodeproj` is a package, so its contents are skipped by the
            // option above; the one file inside that matters is read directly.
            let file: URL
            if name.hasSuffix(".xcodeproj") {
                // Whichever of the two formats the project is in.
                let old = url.appendingPathComponent("project.pbxproj")
                file = FileManager.default.fileExists(atPath: old.path)
                    ? old : url.appendingPathComponent("project.xcproj")
            } else if name.hasSuffix(".swift") || name.hasSuffix(".kt") || name == "Package.resolved"
                        || name.hasPrefix("build.gradle") || name.hasPrefix("settings.gradle") || name == "libs.versions.toml" {
                file = url
            } else {
                continue
            }
            let values = try? file.resourceValues(forKeys: Set(keys))
            entries.append((file.path, values?.fileSize ?? -1, values?.contentModificationDate?.timeIntervalSince1970 ?? 0))
        }
        // Sorted so the digest does not depend on the order the disk lists them.
        for entry in entries.sorted(by: { $0.0 < $1.0 }) {
            files += 1
            hasher.combine(entry.0)
            hasher.combine(entry.1)
            hasher.combine(entry.2)
        }
        self.files = files
        self.digest = hasher.finalize()
    }
}
