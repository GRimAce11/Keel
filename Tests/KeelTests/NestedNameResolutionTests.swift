import Foundation
import Testing
@testable import KeelKit

/// A bare name inside a type means that type's own nested declaration before
/// anything else of the same name, as it does to the compiler. `CodingKeys` is
/// the case that matters: nearly every hand-written `Codable` type declares its
/// own, and linking one to another's invents dependencies between modules.
@Suite("Nested name resolution")
struct NestedNameResolutionTests {

    private func file(_ path: String, _ source: String) -> FileAnalysis {
        SwiftSourceAnalyzer().analyze(source: source, path: path)
    }

    private func graph(_ files: [FileAnalysis]) -> TypeGraph {
        TypeGraphBuilder(inputs: .init(
            targets: [Target(
                name: "App", productType: .application, bundleIdentifier: nil,
                deploymentTarget: nil, swiftVersion: nil, platform: nil, strictConcurrency: nil
            )],
            modules: [
                Module(name: "Core", path: "Core", swiftFileCount: 1, role: .core),
                Module(name: "Features", path: "Features", swiftFileCount: 1, role: .features),
            ],
            features: [Feature(name: "Projects", path: "Features/Projects", layers: [], swiftFileCount: 1)],
            analysis: SourceAnalysis(files: files)
        )).build()
    }

    private static let signInOptions = """
        struct SignInOptions: Decodable {
            var apple: Bool
            private enum CodingKeys: String, CodingKey { case apple }

            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                apple = try c.decodeIfPresent(Bool.self, forKey: .apple) ?? true
            }
        }
        """

    /// No edge from `SignInOptions` may leave Core.
    private func expectNoCrossing(_ graph: TypeGraph) {
        let leaving = graph.references.filter { $0.from.hasPrefix("SignInOptions") && !$0.to.hasPrefix("SignInOptions") }
        #expect(leaving.isEmpty, "unexpected: \(leaving.map(\.describedInFull))")
    }

    @Test("The reported case: two nested private CodingKeys in different modules")
    func reportedCase() {
        expectNoCrossing(graph([
            file("Core/Auth/SignInOptions.swift", Self.signInOptions),
            file("Features/Projects/Models/Project.swift", """
                struct ProjectList: Decodable {
                    let projects: [String]
                    private enum CodingKeys: String, CodingKey { case projects }
                }
                """),
        ]))
    }

    @Test("A CodingKeys declared in an extension elsewhere does not win")
    func extensionDeclaredElsewhere() {
        expectNoCrossing(graph([
            file("Core/Auth/SignInOptions.swift", Self.signInOptions),
            file("Features/Projects/Models/Project.swift", """
                struct ProjectList: Decodable { let projects: [String] }
                extension ProjectList {
                    private enum CodingKeys: String, CodingKey { case projects }
                }
                """),
        ]))
    }

    @Test("A top-level type of the same name elsewhere does not win over the nested one")
    func topLevelElsewhere() {
        expectNoCrossing(graph([
            file("Core/Auth/SignInOptions.swift", Self.signInOptions),
            file("Features/Projects/Models/Keys.swift", "enum CodingKeys: String, CodingKey { case projects }\n"),
        ]))
    }

    @Test("A private type in another file is never a candidate")
    func privateElsewhereIsInvisible() {
        let result = graph([
            file("Core/Auth/Session.swift", """
                struct Session {
                    let token: Token
                }
                """),
            file("Features/Projects/Models/Token.swift", "private struct Token {}\n"),
        ])
        #expect(!result.references.contains { $0.from == "Session" && $0.to == "Token" })
    }

    @Test("A visible top-level type is still found when nothing nested has the name")
    func topLevelStillResolves() {
        let result = graph([
            file("Core/Auth/Session.swift", "struct Session { let token: Token }\n"),
            file("Core/Auth/Token.swift", "struct Token {}\n"),
        ])
        #expect(result.references.contains { $0.from == "Session" && $0.to == "Token" })
    }
}
