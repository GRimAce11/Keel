import Testing
@testable import KeelKit

@Suite("keel:ignore comments")
struct IgnoreCommentTests {

    private func finding(_ rule: String, _ location: String?) -> Diagnostic {
        Diagnostic(rule: rule, severity: .warning, message: "m", location: location)
    }

    private func apply(_ source: String, _ diagnostics: [Diagnostic]) -> Int {
        let file = SwiftSourceAnalyzer().analyze(source: source, path: "App/A.swift")
        return IgnoreComment.apply([file], to: diagnostics).ignored
    }

    @Test("A comment covers its own line, or the next when it stands alone")
    func coversTheLine() {
        let above = "// keel:ignore some-rule - the view owns it on purpose\nstruct A {}"
        #expect(apply(above, [finding("some-rule", "App/A.swift:2")]) == 1)

        let trailing = "struct A {} // keel:ignore some-rule: known\nstruct B {}"
        #expect(apply(trailing, [finding("some-rule", "App/A.swift:1")]) == 1)
        #expect(apply(trailing, [finding("some-rule", "App/A.swift:2")]) == 0)
    }

    @Test("Another rule, another file, no line or no reason is still reported")
    func staysNarrow() {
        let source = "// keel:ignore some-rule - known\nstruct A {}"
        let others = [
            finding("other-rule", "App/A.swift:2"),
            finding("some-rule", "App/B.swift:2"),
            finding("some-rule", "App/A.swift"),
            finding("some-rule", nil),
        ]
        #expect(apply(source, others) == 0)

        let unexplained = "// keel:ignore some-rule\nstruct A {}"
        #expect(apply(unexplained, [finding("some-rule", "App/A.swift:2")]) == 0)
        // The end of a hyphenated name is not a reason for the start of it.
        #expect(IgnoreComment.find(in: "// keel:ignore task-loads-only-once").isEmpty)
    }

    @Test("Windows line endings count lines the same way")
    func readsCRLF() {
        let source = "import Foundation\r\n// keel:ignore some-rule - known\r\nstruct A {}\r\n"
        #expect(apply(source, [finding("some-rule", "App/A.swift:3")]) == 1)
    }
}
