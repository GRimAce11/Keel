import Foundation

/// The type graph as one interactive HTML page.
///
/// The page is self-contained: no network, no libraries, no server. It holds
/// the project's type names and file paths, so it is as private as the source.
public struct StudioMap {

    public enum MapError: Error, CustomStringConvertible {
        case templateMissing

        public var description: String {
            "The map template is missing from this installation of Keel."
        }
    }

    /// Left in every page, so Keel can tell its own output from anyone else's.
    static let marker = "<!-- Written by keel studio. -->"

    public let model: ProjectModel

    public init(model: ProjectModel) {
        self.model = model
    }

    /// Whether a file's contents are a page this command wrote.
    public static func isGenerated(_ contents: String) -> Bool {
        contents.hasPrefix("<!doctype html>\n\(marker)")
    }

    // MARK: - Opening

    /// Hands the page to whatever opens HTML files here. False when nothing did.
    public static func openInBrowser(_ file: URL) -> Bool {
        #if os(macOS)
        return Shell.run("open", [file.path]).succeeded
        #else
        // Not waited for: xdg-open can stay running as long as the browser
        // it starts does, so only whether it exists can be answered.
        guard Shell.isAvailable("xdg-open") else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["xdg-open", file.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return (try? process.run()) != nil
        #endif
    }

    // MARK: - Data

    struct Page: Encodable {
        struct Node: Encodable {
            let id: String
            let kind: String
            let role: String
            let module: String
            let path: String
            let line: Int
        }

        struct Edge: Encodable {
            /// Indices into `nodes`.
            let s: Int
            let t: Int
            let kind: String
            let file: String
            let line: Int
        }

        let name: String
        let platform: String
        let root: Int?
        let nodes: [Node]
        let edges: [Edge]
    }

    func data() -> Page {
        let graph = model.typeGraph

        // Keyed by name and file: two targets may each declare one name.
        var index: [TypeID: Int] = [:]
        var nodes: [Page.Node] = []
        for node in graph.nodes where index[node.id] == nil {
            index[node.id] = nodes.count
            nodes.append(Page.Node(
                id: node.name,
                kind: node.kind.rawValue,
                role: node.role.rawValue,
                module: node.owner.module ?? "(no folder)",
                path: node.path,
                line: node.line
            ))
        }

        // Every declaration a reference may reach, as `keel impact` reads it.
        var edges: [Page.Edge] = []
        for reference in graph.references {
            guard let source = index[reference.fromID] else { continue }
            for id in reference.possibleToIDs {
                guard let target = index[id], target != source else { continue }
                edges.append(Page.Edge(
                    s: source,
                    t: target,
                    kind: reference.kind.rawValue,
                    file: reference.file,
                    line: reference.line
                ))
            }
        }

        let root = model.architecture.compositionRoot.flatMap { name in
            nodes.firstIndex { $0.id == name }
        }

        return Page(
            name: model.name,
            platform: model.platform.rawValue,
            root: root,
            nodes: nodes,
            edges: edges
        )
    }

    /// How many types and links the page draws.
    public var size: (types: Int, links: Int) {
        let page = data()
        return (page.nodes.count, page.edges.count)
    }

    // MARK: - Page

    public func html() throws -> String {
        guard let url = Bundle.module.url(forResource: "Studio", withExtension: nil),
              let template = try? String(
                  contentsOf: url.appendingPathComponent("map.html.tpl"),
                  encoding: .utf8
              )
        else { throw MapError.templateMissing }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // "<" only occurs inside JSON strings, and escaping it there keeps a
        // name or path from closing the <script> element that holds the data.
        let payload = String(decoding: try encoder.encode(data()), as: UTF8.self)
            .replacingOccurrences(of: "<", with: "\\u003c")

        // Split before filling in, so nothing in the project's name or data is
        // ever read as a placeholder.
        let halves = template.components(separatedBy: "__DATA__")
        guard halves.count == 2 else { throw MapError.templateMissing }
        return halves[0].replacingOccurrences(of: "__TITLE__", with: Self.escaped(model.name))
            + payload
            + halves[1]
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
