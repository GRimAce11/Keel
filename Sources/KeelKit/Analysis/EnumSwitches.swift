import SwiftSyntax

/// An enum and the names of its cases, as one file declares it.
public struct EnumCases: Codable, Sendable, Equatable {
    /// Qualified name: `Outer.Kind`.
    public let name: String
    public let cases: [String]

    public init(name: String, cases: [String]) {
        self.name = name
        self.cases = cases
    }
}

/// A `switch` with no `default`, by the enum cases it names.
public struct ExhaustiveSwitch: Codable, Sendable, Equatable {
    public let path: String
    public let line: Int
    public let cases: [String]
    /// The type names written in front of cases, as in `Kind.first`. Usually
    /// empty, since Swift lets them be left out.
    public let qualifiers: [String]
    /// A bare `.none` was written: an optional's `nil`, or a case of that
    /// name. Only the enum's own cases settle which.
    public var namesNone: Bool?
}

/// Collects enum declarations, and the switches that would stop compiling if
/// one of those enums gained a case.
///
/// A switch with `default`, `case _` or a bare `case let x` covers any case, so
/// it is not kept. Neither is one whose patterns are not plainly enum cases.
final class EnumSwitchVisitor: SyntaxVisitor {

    private let path: String
    private let converter: SourceLocationConverter
    private(set) var enums: [EnumCases] = []
    private(set) var switches: [ExhaustiveSwitch] = []
    private var enclosing: [String] = []

    init(path: String, converter: SourceLocationConverter) {
        self.path = path
        self.converter = converter
        super.init(viewMode: .sourceAccurate)
    }

    // MARK: Nesting

    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind { enter(node.name.text) }
    override func visitPost(_ node: StructDeclSyntax) { leave() }
    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind { enter(node.name.text) }
    override func visitPost(_ node: ClassDeclSyntax) { leave() }
    override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind { enter(node.name.text) }
    override func visitPost(_ node: ActorDeclSyntax) { leave() }
    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        enter(TypeName.base(of: node.extendedType.trimmedDescription))
    }
    override func visitPost(_ node: ExtensionDeclSyntax) { leave() }

    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        _ = enter(node.name.text)
        let cases = Self.caseNames(in: node.memberBlock.members)
        enums.append(EnumCases(name: enclosing.joined(separator: "."), cases: cases))
        return .visitChildren
    }
    override func visitPost(_ node: EnumDeclSyntax) { leave() }

    private func enter(_ name: String) -> SyntaxVisitorContinueKind {
        enclosing.append(Self.unquoted(name))
        return .visitChildren
    }

    private func leave() {
        if !enclosing.isEmpty { enclosing.removeLast() }
    }

    /// Cases declared directly, including those inside `#if`.
    private static func caseNames(in members: MemberBlockItemListSyntax) -> [String] {
        members.flatMap { member -> [String] in
            if let declaration = member.decl.as(EnumCaseDeclSyntax.self) {
                return declaration.elements.map { unquoted($0.name.text) }
            }
            guard let conditional = member.decl.as(IfConfigDeclSyntax.self) else { return [] }
            return conditional.clauses.flatMap { clause -> [String] in
                guard case .decls(let inner)? = clause.elements else { return [] }
                return caseNames(in: inner)
            }
        }
    }

    private static func unquoted(_ name: String) -> String {
        name.filter { $0 != "`" }
    }

    // MARK: Switches

    private struct Read {
        var cases: [String] = []
        var qualifiers: [String] = []
        var namesNone = false
        /// Covers anything, or is not a switch over an enum's cases.
        var ignored = false
    }

    override func visit(_ node: SwitchExprSyntax) -> SyntaxVisitorContinueKind {
        var read = Read()
        Self.read(node.cases, into: &read)
        if !read.ignored, !read.cases.isEmpty {
            let line = converter.location(for: node.positionAfterSkippingLeadingTrivia).line
            switches.append(ExhaustiveSwitch(
                path: path, line: line, cases: read.cases,
                // `Self` is whichever type the switch is written in.
                qualifiers: read.qualifiers.map { written in
                    // An extension of a nested type is entered as `Outer.Kind`.
                    guard written == "Self", let type = enclosing.last?.split(separator: ".").last else { return written }
                    return String(type)
                },
                namesNone: read.namesNone
            ))
        }
        return .visitChildren
    }

    private static func read(_ list: SwitchCaseListSyntax, into read: inout Read) {
        for element in list {
            switch element {
            case .switchCase(let switchCase):
                guard case .case(let label) = switchCase.label else {
                    read.ignored = true
                    continue
                }
                for item in label.caseItems {
                    add(item.pattern, guarded: item.whereClause != nil, to: &read)
                }
            case .ifConfigDecl(let conditional):
                for clause in conditional.clauses {
                    if case .switchCases(let inner)? = clause.elements {
                        self.read(inner, into: &read)
                    }
                }
            }
        }
    }

    private static func add(_ pattern: PatternSyntax, guarded: Bool, to read: inout Read) {
        if let binding = pattern.as(ValueBindingPatternSyntax.self) {
            add(binding.pattern, guarded: guarded, to: &read)
        } else if pattern.is(IdentifierPatternSyntax.self) || pattern.is(WildcardPatternSyntax.self) {
            if !guarded { read.ignored = true }
        } else if let expression = pattern.as(ExpressionPatternSyntax.self)?.expression {
            add(expression, guarded: guarded, to: &read)
        } else {
            read.ignored = true
        }
    }

    private static func add(_ expression: ExprSyntax, guarded: Bool, to read: inout Read) {
        if expression.is(DiscardAssignmentExprSyntax.self) || expression.is(PatternExprSyntax.self) {
            if !guarded { read.ignored = true }
        } else if expression.is(NilLiteralExprSyntax.self) {
            return
        } else if let optional = expression.as(OptionalChainingExprSyntax.self) {
            add(optional.expression, guarded: guarded, to: &read)
        } else if let call = expression.as(FunctionCallExprSyntax.self) {
            add(call.calledExpression, guarded: guarded, to: &read)
        } else if let member = expression.as(MemberAccessExprSyntax.self) {
            let name = unquoted(member.declName.baseName.text)
            // `.some(x)` covers every case of the wrapped enum.
            if name == "some" { read.ignored = true }
            if name == "none", member.base == nil {
                read.namesNone = true
                return
            }
            read.cases.append(name)
            if let base = member.base {
                let written = TypeName.base(of: base.trimmedDescription)
                read.qualifiers.append(String(written.split(separator: ".").last ?? ""))
            }
        } else {
            read.ignored = true
        }
    }
}
