import Foundation
import TreeSitter
import TreeSitterKotlin

/// A parsed Kotlin file, and the few tree-sitter calls Keel needs to walk it.
///
/// tree-sitter's C API is used directly rather than through a Swift wrapper:
/// Keel reads a tree once, top to bottom, and needs node types, children,
/// field names and text — a dozen functions, not a framework.
final class KotlinSyntax {

    private(set) var source: [UInt8]
    private let parser: OpaquePointer
    private let tree: OpaquePointer

    /// The grammar loses the annotations of a declaration when a comment comes
    /// before one with arguments, so comments are blanked and the file read
    /// again. Lines and offsets stay where they were.
    convenience init?(source text: String) {
        let bytes = Array(text.utf8)
        guard let first = KotlinSyntax(bytes: bytes) else { return nil }
        let comments = first.root.descendants()
            .filter { $0.type.hasSuffix("comment") }
            .map { Int(ts_node_start_byte($0.raw))..<Int(ts_node_end_byte($0.raw)) }
        var blanked = bytes
        for range in comments {
            for index in range where blanked[index] != UInt8(ascii: "\n") && blanked[index] != UInt8(ascii: "\r") {
                blanked[index] = UInt8(ascii: " ")
            }
        }
        self.init(bytes: blanked)
    }

    private init?(bytes: [UInt8]) {
        source = bytes
        guard let parser = ts_parser_new() else { return nil }
        guard ts_parser_set_language(parser, tree_sitter_kotlin()) else {
            ts_parser_delete(parser)
            return nil
        }
        let parsed = source.withUnsafeBufferPointer { buffer in
            buffer.baseAddress.flatMap { base in
                base.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                    ts_parser_parse_string(parser, nil, $0, UInt32(buffer.count))
                }
            }
        }
        guard let tree = parsed else {
            ts_parser_delete(parser)
            return nil
        }
        self.parser = parser
        self.tree = tree
    }

    deinit {
        ts_tree_delete(tree)
        ts_parser_delete(parser)
    }

    var root: Node { Node(raw: ts_tree_root_node(tree), syntax: self) }

    struct Node {
        let raw: TSNode
        unowned let syntax: KotlinSyntax

        var type: String { String(cString: ts_node_type(raw)) }
        var isNamed: Bool { ts_node_is_named(raw) }
        var isError: Bool { ts_node_is_error(raw) || ts_node_is_missing(raw) }

        /// 1-based, as every other line Keel prints.
        var line: Int { Int(ts_node_start_point(raw).row) + 1 }

        var text: String {
            let start = Int(ts_node_start_byte(raw)), end = Int(ts_node_end_byte(raw))
            guard start <= end, end <= syntax.source.count else { return "" }
            return String(decoding: syntax.source[start..<end], as: UTF8.self)
        }

        var children: [Node] {
            (0..<ts_node_child_count(raw)).map { Node(raw: ts_node_child(raw, $0), syntax: syntax) }
        }

        var namedChildren: [Node] {
            (0..<ts_node_named_child_count(raw)).map { Node(raw: ts_node_named_child(raw, $0), syntax: syntax) }
        }

        func child(ofType type: String) -> Node? { namedChildren.first { $0.type == type } }
        func children(ofType type: String) -> [Node] { namedChildren.filter { $0.type == type } }

        /// Every descendant, depth first, skipping into nodes `descend` refuses.
        func descendants(where descend: (Node) -> Bool = { _ in true }) -> [Node] {
            var found: [Node] = []
            var stack = namedChildren.reversed() as [Node]
            while let node = stack.popLast() {
                found.append(node)
                if descend(node) { stack.append(contentsOf: node.namedChildren.reversed()) }
            }
            return found
        }
    }
}
