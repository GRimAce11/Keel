import Foundation
import SwiftSyntax

/// A callback a system framework runs off the main thread, written where it
/// may inherit the main actor. In Swift 6 language mode that traps on entry
/// (`_dispatch_assert_queue_fail`), and the compiler does not warn.
///
/// Only APIs whose callbacks Swift imports as non-`Sendable` are listed.
/// Completion handlers are imported as `@Sendable` (SE-0463), so they do not
/// inherit isolation and are left alone.
public struct IsolationHazard: Codable, Sendable, Equatable {

    public enum API: String, Codable, Sendable {
        case artwork
        case remoteCommand
        case audioTap
        case backgroundTask
        case audioSessionSelector
        case watchSessionDelegate

        var description: String {
            switch self {
            case .artwork: return "the MPMediaItemArtwork request handler"
            case .remoteCommand: return "an MPRemoteCommand handler"
            case .audioTap: return "an audio tap block"
            case .backgroundTask: return "a BGTaskScheduler launch handler"
            case .audioSessionSelector: return "an AVAudioSession notification selector"
            case .watchSessionDelegate: return "a WCSessionDelegate method"
            }
        }
    }

    public let api: API
    public let path: String
    public let line: Int
    /// The type the code is written in, if any.
    public let typeName: String?
    /// Whether an enclosing declaration says `@MainActor` itself. When false,
    /// the type's other declarations decide.
    public let explicitlyMainActor: Bool
}

/// Finds `IsolationHazard` candidates in one file. Code that is already
/// `nonisolated`, `@Sendable`, in an actor or in `Task.detached` is skipped.
final class IsolationHazardVisitor: SyntaxVisitor {

    private let path: String
    private let converter: SourceLocationConverter
    private var found: [IsolationHazard] = []
    private var selectors: Set<String> = []
    private var functions: [(name: String, node: FunctionDeclSyntax)] = []

    init(path: String, converter: SourceLocationConverter) {
        self.path = path
        self.converter = converter
        super.init(viewMode: .sourceAccurate)
    }

    /// Call after walking the tree.
    func hazards() -> [IsolationHazard] {
        for function in functions where selectors.contains(function.name) {
            record(.audioSessionSelector, at: Syntax(function.node))
        }
        return found.sorted { $0.line < $1.line }
    }

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        functions.append((node.name.text, node))
        return .visitChildren
    }

    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        watchDelegate(node.inheritanceClause, node.memberBlock)
        return .visitChildren
    }

    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        watchDelegate(node.inheritanceClause, node.memberBlock)
        return .visitChildren
    }

    private func watchDelegate(_ inheritance: InheritanceClauseSyntax?, _ members: MemberBlockSyntax) {
        let conforms = inheritance?.inheritedTypes.contains {
            $0.type.trimmedDescription.hasSuffix("WCSessionDelegate")
        } ?? false
        guard conforms else { return }
        for member in members.members {
            guard let function = member.decl.as(FunctionDeclSyntax.self),
                  function.name.text.hasPrefix("session") else { continue }
            record(.watchSessionDelegate, at: Syntax(function))
        }
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        let member = node.calledExpression.as(MemberAccessExprSyntax.self)
        let name = member?.declName.baseName.text
            ?? node.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text
        let labels = node.arguments.map { $0.label?.text }

        switch name {
        case "MPMediaItemArtwork":
            closure(of: node, labelled: "requestHandler", .artwork)
        case "addTarget":
            // UIControl's addTarget takes a selector; only remote commands
            // (`center.playCommand`) take a closure.
            if member?.base?.trimmedDescription.hasSuffix("Command") == true {
                closure(of: node, labelled: "handler", .remoteCommand)
            }
        case "installTap":
            closure(of: node, labelled: "block", .audioTap)
        case "register":
            // With a queue of its own choosing the handler may well be on the
            // main one; only `using: nil` is certainly a background queue.
            if labels.contains("forTaskWithIdentifier"),
               node.arguments.first(where: { $0.label?.text == "using" })?.expression.is(NilLiteralExprSyntax.self) == true {
                closure(of: node, labelled: "launchHandler", .backgroundTask)
            }
        case "addObserver":
            selector(in: node)
        default:
            break
        }
        return .visitChildren
    }

    private func closure(of call: FunctionCallExprSyntax, labelled label: String, _ api: IsolationHazard.API) {
        guard let closure = call.trailingClosure
            ?? call.arguments.first(where: { $0.label?.text == label })?.expression.as(ClosureExprSyntax.self),
            !Self.isSendable(closure)
        else { return }
        record(api, at: Syntax(call))
    }

    /// `addObserver(self, selector: #selector(x), name: AVAudioSession.…)`.
    private func selector(in call: FunctionCallExprSyntax) {
        func argument(_ label: String) -> ExprSyntax? {
            call.arguments.first { $0.label?.text == label }?.expression
        }
        guard argument("name")?.trimmedDescription.hasPrefix("AVAudioSession.") == true,
              let macro = argument("selector")?.as(MacroExpansionExprSyntax.self),
              let target = macro.arguments.first?.expression.trimmedDescription
        else { return }
        let name = target.prefix { $0 != "(" }.split(separator: ".").last
        if let name { selectors.insert(String(name)) }
    }

    private static func isSendable(_ closure: ClosureExprSyntax) -> Bool {
        closure.signature?.attributes.description.contains("@Sendable") ?? false
    }

    /// Records the site unless something around it already takes it off the
    /// main actor.
    private func record(_ api: IsolationHazard.API, at node: Syntax) {
        var typeName: String?
        var mainActor = false
        var current: Syntax? = node

        while let syntax = current {
            if let closure = syntax.as(ClosureExprSyntax.self), Self.isSendable(closure) { return }
            if let call = syntax.as(FunctionCallExprSyntax.self),
               call.calledExpression.trimmedDescription == "Task.detached" { return }
            if syntax.is(ActorDeclSyntax.self) { return }

            if let declaration = syntax.asProtocol(WithModifiersSyntax.self),
               declaration.modifiers.contains(where: { $0.name.text == "nonisolated" }) { return }
            if let declaration = syntax.asProtocol(WithAttributesSyntax.self),
               declaration.attributes.description.contains("@MainActor") {
                mainActor = true
            }

            if typeName == nil {
                if let declaration = syntax.as(ClassDeclSyntax.self) { typeName = declaration.name.text }
                if let declaration = syntax.as(StructDeclSyntax.self) { typeName = declaration.name.text }
                if let declaration = syntax.as(EnumDeclSyntax.self) { typeName = declaration.name.text }
                if let declaration = syntax.as(ExtensionDeclSyntax.self) {
                    typeName = TypeName.base(of: declaration.extendedType.trimmedDescription)
                }
            }
            current = syntax.parent
        }

        found.append(IsolationHazard(
            api: api,
            path: path,
            line: converter.location(for: node.positionAfterSkippingLeadingTrivia).line,
            typeName: typeName,
            explicitlyMainActor: mainActor
        ))
    }
}
