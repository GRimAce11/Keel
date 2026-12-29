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

/// An `else` runs when the model already exists. It is taken to load again, and
/// left alone, when it awaits (or starts with `async let`) something of the
/// model's, including under another name it is bound to there, a helper of the
/// view's own, or the very call the first load makes. A call on anything else,
/// such as logging, is not.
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

            if let branch, branch.elseBody == nil,
               let name = Self.nilTested(branch.conditions, with: "!="),
               branch.body.statements.last?.item.is(ReturnStmtSyntax.self) == true {
                // `if model != nil { return }` is the same guard, spelled out.
                let rest = Array(statements.dropFirst(index + 1))
                if !Self.reloads(name, in: Syntax(branch.body), like: rest) {
                    report(name, at: branch, when: rest)
                }
            } else if let branch, let name = Self.nilTested(branch.conditions) {
                if let otherwise = branch.elseBody,
                   Self.reloads(name, in: Syntax(otherwise), like: Array(branch.body.statements)) { continue }
                report(name, at: branch, when: Array(branch.body.statements))
            } else if let check = item.as(GuardStmtSyntax.self), let name = Self.nilTested(check.conditions) {
                let rest = Array(statements.dropFirst(index + 1))
                if !Self.reloads(name, in: Syntax(check.body), like: rest) {
                    report(name, at: check, when: rest)
                }
            }
        }
    }

    /// `x` in a condition written `x == nil`, `self.x == nil` or `nil == x`.
    private static func nilTested(
        _ conditions: ConditionElementListSyntax, with comparison: String = "=="
    ) -> String? {
        for element in conditions {
            let words = element.condition.trimmedDescription
                .split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.count == 3, words[1] == comparison, words[0] == "nil" || words[2] == "nil" else { continue }
            let tested = words[0] == "nil" ? words[2] : words[0]
            let name = tested.hasPrefix("self.") ? String(tested.dropFirst(5)) : tested
            if !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) { return name }
        }
        return nil
    }

    private static func reloads(_ name: String, in otherwise: Syntax, like first: [CodeBlockItemSyntax]) -> Bool {
        let loaded = Set(first.flatMap { awaited(in: Syntax($0)) }.filter(isCall).map(written))
        let model = aliases(of: name, in: otherwise)
        return awaited(in: otherwise).contains { expression in
            let what = written(expression)
            if model.contains(where: { what.hasPrefix($0 + ".") }) { return true }
            // A call with no receiver is a method of the view's own.
            return isCall(expression) && (!what.contains(".") || loaded.contains(what))
        }
    }

    /// `name`, and what `let m = model` or `if let m = model` calls it.
    private static func aliases(of name: String, in node: Syntax) -> Set<String> {
        var names: Set<String> = [name]
        var stack = [node]
        while let next = stack.popLast() {
            if let binding = next.as(OptionalBindingConditionSyntax.self),
               let value = binding.initializer?.value, written(value) == name {
                names.insert(binding.pattern.trimmedDescription)
            }
            if let binding = next.as(PatternBindingSyntax.self),
               let value = binding.initializer?.value, written(value) == name {
                names.insert(binding.pattern.trimmedDescription)
            }
            stack.append(contentsOf: next.children(viewMode: .sourceAccurate))
        }
        return names
    }

    private static func isCall(_ expression: ExprSyntax) -> Bool {
        if let attempt = expression.as(TryExprSyntax.self) { return isCall(attempt.expression) }
        return expression.is(FunctionCallExprSyntax.self)
    }

    /// What is called, or read, without `self`, `Self` or optional marks:
    /// `model.load` in `try self.model?.load()`.
    private static func written(_ expression: ExprSyntax) -> String {
        if let attempt = expression.as(TryExprSyntax.self) { return written(attempt.expression) }
        let named = expression.as(FunctionCallExprSyntax.self)?.calledExpression ?? expression
        let text = named.trimmedDescription.filter { !$0.isWhitespace && $0 != "?" && $0 != "!" }
        for prefix in ["self.", "Self."] where text.hasPrefix(prefix) { return String(text.dropFirst(5)) }
        return text
    }

    private static func awaited(in node: Syntax) -> [ExprSyntax] {
        let finder = AwaitFinder(viewMode: .sourceAccurate)
        finder.walk(node)
        return finder.expressions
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
        return !finder.expressions.isEmpty
    }

    /// An `await` inside a closure, such as `Task { }`, is not this task's.
    private final class AwaitFinder: SyntaxVisitor {
        private(set) var expressions: [ExprSyntax] = []

        override func visit(_ node: AwaitExprSyntax) -> SyntaxVisitorContinueKind {
            expressions.append(node.expression)
            return .skipChildren
        }

        /// `async let` starts the work; the `await` after it names only the result.
        override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
            guard node.modifiers.contains(where: { $0.name.text == "async" }) else { return .visitChildren }
            expressions.append(contentsOf: node.bindings.compactMap { $0.initializer?.value })
            return .visitChildren
        }

        override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
            .skipChildren
        }
    }
}
