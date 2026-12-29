import Testing
@testable import KeelKit

@Suite("What a split label rests on")
struct SplitLabelTests {

    private func facts(_ count: Int) -> [ArchitectureEvidence] {
        (1...count).map { .init("Fact \($0).", basis: .structuralRelationship) }
    }

    @Test("Coupled lists its facts, counts the rest and says what check reports")
    func coupled() {
        let grounds = Finding(value: FeatureIsolation.coupled, evidence: facts(5))
            .erased("Feature isolation").grounds

        #expect(Array(grounds.prefix(4)) == ["Fact 1.", "Fact 2.", "Fact 3.", "and 2 more"])
        #expect(grounds.last?.contains("keel check") == true)
    }

    @Test("Mixed lists its facts and gives no verdict")
    func mixed() {
        let grounds = Finding(value: PresentationFlow.mixed, evidence: facts(2))
            .erased("Screen data").grounds

        #expect(grounds == ["Fact 1.", "Fact 2."])
    }

    @Test("A settled label needs no grounds")
    func settled() {
        let finding = Finding(value: FeatureIsolation.isolated, evidence: facts(2))
        #expect(finding.erased("Feature isolation").grounds.isEmpty)
    }
}
