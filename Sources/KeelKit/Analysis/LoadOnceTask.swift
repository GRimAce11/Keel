import Foundation
import SwiftSyntax

/// A `.task` that creates its model only while there is none, then awaits the
/// load:
///
///     .task {
///         if viewModel == nil {
///             viewModel = ViewModel()
///             await viewModel?.load()
///         }
///     }
///
/// The view disappearing cancels the task. On the next appearance the model
/// exists, so the load is skipped and may never have finished. It compiles and
/// looks right.
public struct LoadOnceTask: Codable, Sendable, Equatable {

    /// What the guard tests for `nil`.
    public let property: String
    public let path: String
    public let line: Int
}

/// An `else` that awaits runs when the model already exists, so a task with one
/// is left alone.
///
/// Looks for that one shape and nothing wider: the assignment comes first, in
/// a statement of its own, and the `await` after it. Assigning what was
/// awaited — `items = await load()` — leaves `nil` behind when cancelled, and
/// is tried again.
final class LoadOnceTaskVisitor: SyntaxVisitor {

    private let path: String
    private let converter: SourceLocationConverter
    private(set) var tasks: [LoadOnceTask] = []

    init(path: String, converter: SourceLocationConverter) {
        self.path = path
        self.converter = converter
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        guard let callee = node.calledExpression.as(MemberAccessExprSyntax.self),
              callee.declName.baseName.text == "task",
              // With an `id` the author has said when it runs again.
              !node.arguments.contains(where: { $0.label?.text == "id" }),
              let closure = node.trailingClosure
                  ?? node.arguments.compactMap({ $0.expression.as(ClosureExprSyntax.self) }).first
        else { return .visitChildren }

        inspect(Array(closure.statements))
        return .visitChildren
    }

    private func inspect(_ statements: [CodeBlockItemSyntax]) {
        for (index, statement) in statements.enumerated() {
            let item = Syntax(statement.item)
            let branch = item.as(ExpressionStmtSyntax.self)?.expression.as(IfExprSyntax.self)
                ?? item.as(IfExprSyntax.self)

            if let branch, let name = Self.nilTested(branch.conditions) {
                if let otherwise = branch.elseBody, Self.awaits(otherwise) { continue }
                report(name, at: branch, when: Array(branch.body.statements))
            } else if let check = item.as(GuardStmtSyntax.self), let name = Self.nilTested(check.conditions),
                      !Self.awaits(check.body) {
                report(name, at: check, when: Array(statements.dropFirst(index + 1)))
            }
        }
    }

    /// `x` in a condition written `x == nil` or `self.x == nil`.
    private static func nilTested(_ conditions: ConditionElementListSyntax) -> String? {
        for element in conditions {
            let words = element.condition.trimmedDescription
                .split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.count == 3, words[1] == "==", words[2] == "nil" else { continue }
            let name = words[0].hasPrefix("self.") ? String(words[0].dropFirst(5)) : words[0]
            if !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) { return name }
        }
        return nil
    }

    private func report(_ name: String, at node: some SyntaxProtocol, when guarded: [CodeBlockItemSyntax]) {
        guard let assigned = guarded.firstIndex(where: { Self.assigns(name, $0) }),
              guarded.dropFirst(assigned + 1).contains(where: { Self.awaits($0) })
        else { return }

        let line = converter.location(for: node.positionAfterSkippingLeadingTrivia).line
        tasks.append(LoadOnceTask(property: name, path: path, line: line))
    }

    private static func assigns(_ name: String, _ statement: CodeBlockItemSyntax) -> Bool {
        guard let sequence = Syntax(statement.item).as(SequenceExprSyntax.self) else { return false }
        let parts = Array(sequence.elements)
        guard parts.count >= 3, parts[1].is(AssignmentExprSyntax.self), !awaits(statement) else { return false }
        let target = parts[0].trimmedDescription
        return target == name || target == "self.\(name)"
    }

    private static func awaits(_ node: some SyntaxProtocol) -> Bool {
        let finder = AwaitFinder(viewMode: .sourceAccurate)
        finder.walk(node)
        return finder.found
    }

    /// An `await` inside a closure, such as `Task { }`, is not this task's.
    private final class AwaitFinder: SyntaxVisitor {
        private(set) var found = false

        override func visit(_ node: AwaitExprSyntax) -> SyntaxVisitorContinueKind {
            found = true
            return .skipChildren
        }

        override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
            .skipChildren
        }
    }
}
