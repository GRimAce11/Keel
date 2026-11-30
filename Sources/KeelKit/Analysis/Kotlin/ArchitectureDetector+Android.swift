import Foundation

/// The five findings whose evidence is platform-specific, read the way an
/// Android project shows them. The other nine come from the type and
/// dependency graphs and are shared with iOS unchanged.
extension ArchitectureDetector {

    func androidPresentation() -> Finding<PresentationPattern> {
        let composables = analysis.declaredTypes.filter { $0.kind == .function && $0.hasAttribute("Composable") }
        let viewModels = typeGraph.types(inRole: .viewModel)
        let fragments = typeGraph.types(inRole: .viewController)
            .filter { node in analysis.declaredTypes.contains { $0.name == node.name && $0.inheritedTypes.contains(where: { $0.hasSuffix("Fragment") }) } }

        guard !composables.isEmpty || !fragments.isEmpty || !typeGraph.types(inRole: .viewController).isEmpty else {
            return Finding(value: .unknown, evidence: [
                .init("No composable, Activity or Fragment declared.", basis: .observedFact),
            ])
        }

        var evidence: [ArchitectureEvidence] = []
        if !composables.isEmpty {
            evidence.append(.init(Prose.count(composables.count, "@Composable function") + " declared.",
                                  basis: .observedFact, locations: composables.map { "\($0.path):\($0.line)" }))
        }
        if !fragments.isEmpty {
            evidence.append(.init(Prose.count(fragments.count, "Fragment") + " declared.",
                                  basis: .observedFact, locations: fragments.map(\.location)))
        }

        if !viewModels.isEmpty {
            let names = Set(viewModels.map(\.name))
            let screens = Set(typeGraph.references.filter { names.contains($0.to) }.map(\.from))
                .intersection(Set(typeGraph.types(inRole: .view).map(\.name) + typeGraph.types(inRole: .viewController).map(\.name)))
            evidence.append(.init(Prose.count(viewModels.count, "view model") + " declared.",
                                  basis: .observedFact, locations: viewModels.map(\.location)))
            if screens.isEmpty {
                evidence.append(.qualifying("No screen refers to one.", basis: .structuralRelationship))
            } else {
                evidence.append(.init(Prose.count(screens.count, "screen") + " hold or receive one.",
                                      basis: .structuralRelationship))
            }
            return Finding(value: .mvvm, evidence: evidence)
        }

        switch (!composables.isEmpty, !fragments.isEmpty) {
        case (true, true): return Finding(value: .mixed, evidence: evidence)
        case (true, false): return Finding(value: .modelView, evidence: evidence)
        default: return Finding(value: .mvc, evidence: evidence)
        }
    }

    func androidUICoexistence() -> Finding<UICoexistence> {
        let compose = filesImporting(prefix: "androidx.compose.")
        let views = filesImporting(prefixes: ["android.widget", "androidx.fragment", "androidx.recyclerview"])
        // `AndroidView { }` and `ComposeView` are the bridges, from
        // `androidx.compose.ui.viewinterop` and `androidx.compose.ui.platform`.
        let bridges = filesImporting(prefix: "androidx.compose.ui.viewinterop")

        guard compose > 0 || views > 0 else {
            return Finding(value: .unknown, evidence: [.init("Neither Compose nor the View toolkit is imported.", basis: .observedFact)])
        }
        var evidence: [ArchitectureEvidence] = []
        if compose > 0 { evidence.append(.init(Prose.count(compose, "file") + " import Compose.", basis: .observedFact)) }
        if views > 0 { evidence.append(.init(Prose.count(views, "file") + " import widgets, Fragments or RecyclerView.", basis: .observedFact)) }

        switch (compose > 0, views > 0) {
        case (true, false): return Finding(value: .swiftUIOnly, evidence: evidence)
        case (false, true): return Finding(value: .uiKitOnly, evidence: evidence)
        default:
            if bridges > 0 {
                evidence.append(.init(Prose.count(bridges, "file") + " bridge the two with AndroidView.", basis: .observedFact))
                return Finding(value: .bridged, evidence: evidence)
            }
            return Finding(value: .sideBySide, evidence: evidence)
        }
    }

    func androidObservation() -> Finding<ObservationStyle> {
        let flows = source?.usesObservationMacro ?? false
        let liveData = source?.usesObservableObject ?? false
        switch (flows, liveData) {
        case (true, true):
            return Finding(value: .mixed, evidence: [.init("StateFlow or Compose state, and LiveData, are both used.", basis: .observedFact)])
        case (true, false):
            return Finding(value: .observationMacro, evidence: [.init("StateFlow or Compose state is used; LiveData is not.", basis: .observedFact)])
        case (false, true):
            return Finding(value: .observableObject, evidence: [.init("LiveData is used; StateFlow is not.", basis: .observedFact)])
        default:
            return Finding(value: .unknown, evidence: [.init("Neither StateFlow, Compose state nor LiveData is used.", basis: .observedFact)])
        }
    }

    func androidConcurrency() -> Finding<ConcurrencyStyle> {
        let suspending = analysis.asyncFunctionCount
        let coroutines = filesImporting(prefix: "kotlinx.coroutines")
        let rx = filesImporting(prefix: "io.reactivex")
        var evidence: [ArchitectureEvidence] = []
        if suspending > 0 { evidence.append(.init(Prose.count(suspending, "suspend function") + ".", basis: .observedFact)) }
        if coroutines > 0 { evidence.append(.init(Prose.count(coroutines, "file") + " import kotlinx.coroutines.", basis: .observedFact)) }
        if rx > 0 { evidence.append(.init(Prose.count(rx, "file") + " import RxJava.", basis: .observedFact)) }

        switch (suspending > 0 || coroutines > 0, rx > 0) {
        case (true, true): return Finding(value: .mixed, evidence: evidence)
        case (true, false): return Finding(value: .asyncAwait, evidence: evidence)
        case (false, true): return Finding(value: .combine, evidence: evidence)
        default: return Finding(value: .unknown, evidence: [.init("No coroutines and no RxJava.", basis: .observedFact)])
        }
    }

    func androidPersistence() -> Finding<PersistenceStyle> {
        let room = filesImporting(prefix: "androidx.room")
        let realm = filesImporting(prefix: "io.realm")
        let stored = analysis.declaredTypes.filter { $0.hasAttribute("Entity") || $0.hasAttribute("Dao") || $0.hasAttribute("Database") }
        var evidence: [ArchitectureEvidence] = []
        if room > 0 {
            evidence.append(.init(Prose.count(room, "file") + " import Room; " + Prose.count(stored.count, "entity, DAO or database", plural: "entities, DAOs or databases") + " declared.",
                                  basis: .observedFact, locations: stored.map { "\($0.path):\($0.line)" }))
        }
        if realm > 0 { evidence.append(.init(Prose.count(realm, "file") + " import Realm.", basis: .observedFact)) }

        switch (room > 0, realm > 0) {
        case (true, true): return Finding(value: .mixed, evidence: evidence)
        case (true, false): return Finding(value: .swiftData, evidence: evidence)
        case (false, true): return Finding(value: .coreData, evidence: evidence)
        default: return Finding(value: .unknown, evidence: [.init("Neither Room nor Realm is imported.", basis: .observedFact)])
        }
    }

    /// Files importing any package under a prefix. Kotlin imports name
    /// packages, so `androidx.compose.` covers ui, material3 and runtime.
    private func filesImporting(prefix: String) -> Int {
        filesImporting(prefixes: [prefix])
    }

    private func filesImporting(prefixes: [String]) -> Int {
        analysis.files.filter { file in
            file.imports.contains { item in prefixes.contains { item.module.hasPrefix($0) } }
        }.count
    }
}
