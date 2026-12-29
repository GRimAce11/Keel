import Testing
@testable import KeelKit

@Suite("keel report")
struct FalseAlarmReportTests {

    @Test("Names, strings, comments and numbers are all replaced")
    func anonymises() {
        var names: [String: String] = [:]
        let source = """
            // AcmeSecret
            final class AcmeStore: ObservableObject { /* AcmeSecret
            */ let acmeKey = "AcmeSecret \\(acmeKey)"
                let raw = #"Acme "Secret""#, limit = 4242
            }
            """
        let result = FalseAlarmReport.anonymise(source, names: &names)

        #expect(!result.contains("Acme"))
        #expect(!result.contains("Secret"))
        #expect(!result.contains("4242"))
        #expect(result.contains("final class Type1: ObservableObject"))
        #expect(result.split(separator: "\n", omittingEmptySubsequences: false).count == 5)
    }
}
