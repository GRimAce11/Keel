import Foundation
import SwiftSyntax

/// A place the app stores data through an API that needs no database
/// framework, so no import gives it away.
public struct StorageUse: Codable, Sendable, Equatable {

    public enum Store: String, Codable, Sendable {
        case userDefaults
        case keychain
    }

    public let store: Store
    public let path: String
    public let line: Int
}

/// Finds `UserDefaults`, `@AppStorage` and the Keychain's `SecItem` calls.
/// A wrapper from a package hides these, and is not seen.
final class StorageUseVisitor: SyntaxVisitor {

    private static let keychainCalls: Set<String> = [
        "SecItemAdd", "SecItemCopyMatching", "SecItemUpdate", "SecItemDelete",
    ]

    private let path: String
    private let converter: SourceLocationConverter
    private(set) var uses: [StorageUse] = []

    init(path: String, converter: SourceLocationConverter) {
        self.path = path
        self.converter = converter
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        let name = node.baseName.text
        if name == "UserDefaults" { add(.userDefaults, at: node) }
        if Self.keychainCalls.contains(name) { add(.keychain, at: node) }
        return .visitChildren
    }

    /// `let defaults: UserDefaults`, as an injected store is written.
    override func visit(_ node: IdentifierTypeSyntax) -> SyntaxVisitorContinueKind {
        if node.name.text == "UserDefaults" { add(.userDefaults, at: node) }
        return .visitChildren
    }

    override func visit(_ node: AttributeSyntax) -> SyntaxVisitorContinueKind {
        if node.attributeName.trimmedDescription == "AppStorage" { add(.userDefaults, at: node) }
        return .visitChildren
    }

    private func add(_ store: StorageUse.Store, at node: some SyntaxProtocol) {
        let line = converter.location(for: node.positionAfterSkippingLeadingTrivia).line
        let use = StorageUse(store: store, path: path, line: line)
        if uses.last != use { uses.append(use) }
    }
}
