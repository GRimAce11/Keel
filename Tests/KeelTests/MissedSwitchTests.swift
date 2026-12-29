import Testing
@testable import KeelKit

@Suite("Switches that miss a new case")
struct MissedSwitchTests {

    private func analysis(_ source: String) -> SourceAnalysis {
        SourceAnalysis(files: [SwiftSourceAnalyzer().analyze(source: source, path: "A.swift")])
    }

    private func missed(_ body: String, others: String = "") -> [MissedSwitch] {
        let before = "enum Kind { case first, second }\n\(others)\nfunc f(_ k: Kind) {\n\(body)\n}"
        let after = before.replacingOccurrences(
            of: "enum Kind { case first, second }", with: "enum Kind { case first, second, third }"
        )
        return MissedSwitch.find(before: analysis(before), after: analysis(after))
    }

    @Test("A switch naming every old case and no default is reported")
    func reports() {
        let found = missed("switch k { case .first: break\ncase .second: break }")
        #expect(found.map(\.missing) == [["third"]])
        #expect(found.first?.enumName == "Kind")
    }

    @Test("default, case _ and case let cover the new case")
    func catchAlls() {
        for last in ["default", "case _", "case let other"] {
            #expect(missed("switch k { case .first, .second: break\n\(last): break }").isEmpty)
        }
    }

    @Test("A switch already naming the new case is not reported")
    func handled() {
        #expect(missed("switch k { case .first, .second, .third: break }").isEmpty)
    }

    @Test("Two enums with the same case names leave it undecided, unless one is written")
    func ambiguous() {
        let other = "enum Other { case first, second }"
        #expect(missed("switch k { case .first, .second: break }", others: other).isEmpty)
        #expect(missed("switch k { case Kind.first, Kind.second: break }", others: other).count == 1)
    }

    @Test("Bindings, associated values, optionals and #if are read as cases")
    func otherForms() {
        let forms = [
            "switch k { case let .first(value): break\ncase .second(let other): break }",
            "switch k { case .first?: break\ncase .second?: break\ncase nil: break }",
            "switch k { case .first, .second: break\ncase .none: break }",
            "switch k {\n#if DEBUG\ncase .first: break\n#endif\ncase .second: break }",
            "switch k { case .first where ready: break\ncase .first, .second: break }",
        ]
        for form in forms { #expect(missed(form).count == 1, "\(form)") }
    }

    @Test("A case named none, and Self, are read as cases")
    func noneAndSelf() {
        let before = "enum Kind { case none, first\nfunc f() { switch self { case .none: break\ncase Self.first: break } } }"
        let after = before.replacingOccurrences(of: "case none, first", with: "case none, first, second")
        let found = MissedSwitch.find(before: analysis(before), after: analysis(after))
        #expect(found.map(\.missing) == [["second"]])
    }

    @Test("Self in an extension of a nested type is that type")
    func selfInNestedExtension() {
        let before = "struct Outer { enum Kind { case first, second } }\n"
            + "extension Outer.Kind { func f() { switch self { case Self.first: break\ncase Self.second: break } } }"
        let after = before.replacingOccurrences(of: "case first, second", with: "case first, second, third")
        let found = MissedSwitch.find(before: analysis(before), after: analysis(after))
        #expect(found.map(\.missing) == [["third"]])
    }

    @Test("@unknown default, .some and literal cases are left alone")
    func leftAlone() {
        let forms = [
            "switch k { case .first, .second: break\n@unknown default: break }",
            "switch k { case .some(let value): break\ncase .none: break }",
            "switch (k, k) { case (.first, .second): break }",
            "switch n { case 1: break\ncase 2: break }",
        ]
        for form in forms { #expect(missed(form).isEmpty, "\(form)") }
    }
}
