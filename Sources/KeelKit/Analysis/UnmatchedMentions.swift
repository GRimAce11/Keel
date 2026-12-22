import Foundation
import SwiftParser
import SwiftSyntax

/// Files that write a type's name in code where Keel tied nothing to the type.
///
/// The list `where` and `impact` give is only useful if it says where it may
/// be short. A mention outside any type, a key path, or a use of another type
/// with the same name all end up here, for the reader to check. A use that
/// never writes the name, by inference or through a protocol, cannot.
///
/// Read when asked, from the files themselves: only those holding the name are
/// parsed, so comments and strings do not count.
struct UnmatchedMentions {

    let model: ProjectModel

    /// How many are printed before the rest are counted.
    static let shownLimit = 10

    /// `path:line` of the first mention in each such file.
    func locations(of typeName: String) -> [String] {
        let name = TypeName.simple(of: typeName)

        // A file that declares or extends the name, or where a mention was
        // matched, is accounted for.
        var accounted = Set(model.analysis.types.filter { TypeName.simple(of: $0.name) == name }.map(\.path))
        for reference in model.typeGraph.references + model.testReferences
        where TypeName.simple(of: reference.to) == name {
            accounted.insert(reference.file)
        }

        let root = URL(fileURLWithPath: model.rootPath)
        return model.analysis.files.map(\.path).filter { !accounted.contains($0) }.sorted().compactMap { path -> String? in
            guard let source = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8),
                  source.contains(name)
            else { return nil }
            let line = path.hasSuffix(".kt")
                ? Self.firstKotlinLine(writing: name, in: source)
                : Self.firstSwiftLine(writing: name, in: source)
            return line.map { "\(path):\($0)" }
        }
    }

    static func firstSwiftLine(writing name: String, in source: String) -> Int? {
        let tree = Parser.parse(source: source)
        let converter = SourceLocationConverter(fileName: "", tree: tree)
        for token in tree.tokens(viewMode: .sourceAccurate) where token.tokenKind == .identifier(name) {
            return converter.location(for: token.positionAfterSkippingLeadingTrivia).line
        }
        return nil
    }

    /// Imports are left out: importing a name is not using it.
    static func firstKotlinLine(writing name: String, in source: String) -> Int? {
        guard let syntax = KotlinSyntax(source: source) else { return nil }
        // Nodes do not keep their tree alive.
        return withExtendedLifetime(syntax) {
            let identifiers: Set<String> = ["simple_identifier", "type_identifier", "interpolated_identifier"]
            return syntax.root.namedChildren
                .filter { !["package_header", "import_list", "import_header"].contains($0.type) }
                .flatMap { [$0] + $0.descendants() }
                .first { identifiers.contains($0.type) && $0.text == name }?
                .line
        }
    }
}
