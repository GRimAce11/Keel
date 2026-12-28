import Foundation

/// Resolves what the parser saw into a graph of the project's own types.
///
/// The parser reports that `ProfileView` mentions the name `ProfileViewModel`.
/// Only the project as a whole can say whether that name is something the
/// project declares — and if it is not, the mention is Apple's or a package's
/// and has no place in a graph of this codebase. So every mention is looked up,
/// and anything that does not match a declaration is dropped rather than
/// reported weakly. The same rule the import graph follows: what cannot be
/// placed is not asserted.
struct TypeGraphBuilder {

    /// Apple classes that iOS code subclasses, and what subclassing one makes a
    /// type.
    ///
    /// Short on purpose. It exists so that `class ProfileViewController:
    /// UIViewController` is known to be a view controller from the code rather
    /// than from its name, which is the difference between evidence and a
    /// guess. Anything not listed falls through to the naming rules and is
    /// marked as naming-derived — never silently treated as one of these.
    static let appleSuperclasses: [String: TypeRole] = [
        "UIViewController": .viewController,
        "UITableViewController": .viewController,
        "UICollectionViewController": .viewController,
        "UINavigationController": .viewController,
        "UITabBarController": .viewController,
        "UISplitViewController": .viewController,
        "UIPageViewController": .viewController,
        "UIHostingController": .viewController,
        "NSViewController": .viewController,
        "UIView": .view,
        "UIControl": .view,
        "UITableViewCell": .view,
        "UICollectionViewCell": .view,
        "UIStackView": .view,
        "UIScrollView": .view,
        "UILabel": .view,
        "UIButton": .view,
        "UIImageView": .view,
        "NSView": .view,
        "NSManagedObject": .persistence,
    ]

    /// Apple protocols whose conformance settles what a type is for.
    static let appleConformances: [String: TypeRole] = [
        "View": .view,
        "App": .view,
        "Scene": .view,
        "UIViewRepresentable": .view,
        "UIViewControllerRepresentable": .view,
        "PersistentModel": .persistence,
    ]

    /// Name endings that suggest a purpose, longest first so that
    /// `NetworkService` is weighed against `Service` and not against `work`.
    ///
    /// Every one of these is a convention. A type called `ArticleRepository`
    /// is a repository because somebody named it one, and the node says so.
    static let roleSuffixes: [(suffix: String, role: TypeRole)] = [
        ("ViewController", .viewController),
        ("ViewModel", .viewModel),
        ("Presenter", .viewModel),
        ("Repository", .repository),
        ("DataSource", .repository),
        ("Store", .repository),
        ("APIClient", .client),
        ("Client", .client),
        ("Endpoint", .client),
        ("API", .client),
        ("UseCase", .service),
        ("Interactor", .service),
        ("Service", .service),
        ("Manager", .service),
        ("Coordinator", .coordinator),
        ("Router", .coordinator),
        ("Container", .container),
        ("Resolver", .container),
        ("Assembly", .container),
        ("Screen", .view),
        ("View", .view),
        ("Cell", .view),
        ("Entity", .model),
        ("DTO", .model),
        ("Model", .model),
    ]

    let inputs: Inputs

    /// What the builder needs, before a `ProjectModel` exists to hold it.
    struct Inputs {
        let targets: [Target]
        let modules: [Module]
        let features: [Feature]
        /// Production sources only.
        ///
        /// Tests are left out for the same reason architecture detection
        /// leaves them out: a test double imitates the real thing on purpose.
        /// Counting one would let a stub named `StubAPIClient` become part of
        /// the architecture, and would turn every `ProfileViewTests` that
        /// builds an `APIClient` into a view reaching a networking client.
        var analysis: SourceAnalysis
        var platform: Platform = .iOS
    }

    /// What test files mention among the project's own types, resolved the way
    /// production mentions are.
    ///
    /// Kept beside the graph rather than in it, for the reason above: these
    /// answer "what tests this", never "how is this built".
    func testReferences(from parsed: SourceAnalysis) -> [TypeReference] {
        let tests = parsed.files.filter { SourceAnalysis.isTestPath($0.path) }
        guard !tests.isEmpty else { return [] }

        var combined = inputs
        combined.analysis = SourceAnalysis(files: inputs.analysis.withoutReferences().files + tests)

        let production = Set(inputs.analysis.declaredTypes.map(\.name))
        // A test that declares a name of its own means that one.
        let declaredByTest = Dictionary(
            tests.map { ($0.path, Set($0.types.map(\.name))) }, uniquingKeysWith: { first, _ in first }
        )
        return TypeGraphBuilder(inputs: combined).build().references.filter { reference in
            guard let own = declaredByTest[reference.file] else { return false }
            return production.contains(reference.to) && !own.contains(reference.to)
        }
    }

    func build() -> TypeGraph {
        let declarations = inputs.analysis.declaredTypes
        guard !declarations.isEmpty else { return .empty }

        let resolver = FileOwnershipResolver(
            targets: inputs.targets, modules: inputs.modules, features: inputs.features
        )

        // Two indexes, because a name is written both ways. `Outer.Inner` is
        // matched exactly; a bare `Inner` is matched on its last component.
        //
        // Both hold every declaration rather than the last one seen. Two files
        // can declare the same name — legally, in different scopes, or by
        // accident — and an index that keeps one of them would report a
        // resolved edge where there is really a choice nobody made.
        var byQualifiedName: [String: [TypeDeclaration]] = [:]
        var bySimpleName: [String: [TypeDeclaration]] = [:]
        for declaration in declarations {
            byQualifiedName[declaration.name, default: []].append(declaration)
            bySimpleName[TypeName.simple(of: declaration.name), default: []].append(declaration)
        }

        let plainData = inputs.analysis.plainDataNames
        let nodes = declarations
            .map { declaration -> TypeNode in
                var (role, support) = Self.role(of: declaration, platform: inputs.platform)
                // `Endpoint` also names the end of an edge or a line. A plain
                // value called that has only its name to make it networking,
                // and a real request type says more: it conforms to the
                // project's own endpoint protocol.
                if role == .client, support == .conventional, plainData.contains(declaration.name),
                   Self.roleName(of: declaration.name).hasSuffix("Endpoint") {
                    (role, support) = (.other, .undetermined)
                }
                // `IsolationHazard.API` lists which API is meant. A value
                // nested under that bare name is not a client.
                if role == .client, support == .conventional, plainData.contains(declaration.name),
                   declaration.name.hasSuffix(".API") {
                    (role, support) = (.other, .undetermined)
                }
                return TypeNode(
                    name: declaration.name,
                    kind: declaration.kind,
                    path: declaration.path,
                    line: declaration.line,
                    role: role,
                    roleSupport: support,
                    owner: resolver.ownership(of: declaration.path)
                )
            }
            .sorted { ($0.name, $0.path) < ($1.name, $1.path) }

        let references = resolve(
            byQualifiedName: byQualifiedName,
            bySimpleName: bySimpleName
        )

        return TypeGraph(
            nodes: nodes,
            references: references,
            findings: findings(in: references, nodes: nodes)
        )
    }

    // MARK: - Resolution

    private func resolve(
        byQualifiedName: [String: [TypeDeclaration]],
        bySimpleName: [String: [TypeDeclaration]]
    ) -> [TypeReference] {
        /// Every declaration a written name could mean, following Swift's own
        /// lookup closely enough not to invent edges.
        ///
        /// In the compiler's order: the types nested in the enclosing type,
        /// then in each type enclosing that, outwards; then a declaration
        /// whose full name is what was written; then a top-level type of that
        /// name. The nested scope has to come first. Every hand-written
        /// `Codable` type declares its own `CodingKeys`, and a bare
        /// `CodingKeys` inside one means that one, whatever else in the
        /// project carries the name.
        ///
        /// A bare name reaches a nested type only from inside the type that
        /// nests it. Without that, a project with an `L10n.App` would have
        /// every `struct MyApp: App` reported as conforming to it.
        ///
        /// A `private` or `fileprivate` type is visible only in its own file,
        /// so one declared elsewhere is never a candidate.
        func candidates(for written: String, within subject: String?, in path: String) -> [TypeDeclaration] {
            func visible(_ declarations: [TypeDeclaration]?) -> [TypeDeclaration] {
                (declarations ?? []).filter { declaration in
                    declaration.path == path
                        || !["private", "fileprivate"].contains(declaration.accessLevel ?? "")
                }
            }

            if let subject {
                var scope = subject
                while !scope.isEmpty {
                    let nested = visible(byQualifiedName[scope + "." + written])
                    if !nested.isEmpty { return nested }
                    guard let dot = scope.lastIndex(of: ".") else { break }
                    scope = String(scope[scope.startIndex..<dot])
                }
            }

            let exact = visible(byQualifiedName[written])
            if !exact.isEmpty { return exact }

            return visible(bySimpleName[TypeName.simple(of: written)])
                .filter { !$0.name.contains(".") }
        }

        var found: [TypeReference] = []
        var seen: Set<Key> = []
        let resolver = FileOwnershipResolver(
            targets: inputs.targets, modules: inputs.modules, features: inputs.features
        )
        func target(of path: String) -> String? { resolver.ownership(of: path).target }

        /// The one in the same file, then one in the same target, which is
        /// compiled with the mention and needs no import.
        func meant(_ matches: [TypeDeclaration], from path: String) -> TypeDeclaration? {
            let own = target(of: path)
            let together = matches.count > 1 ? matches.filter { target(of: $0.path) == own } : []
            return Self.preferred(together.isEmpty ? matches : together, declaredIn: path)
        }

        for file in inputs.analysis.files {
            for usage in file.references {
                guard let subject = meant(candidates(for: usage.owner, within: nil, in: file.path), from: file.path)
                else { continue }

                let matches = candidates(for: usage.referenced, within: subject.name, in: file.path)
                guard let object = meant(matches, from: file.path) else { continue }
                // A type and the types nested inside it are one component, not
                // two that depend on each other. `AuthManager` naming its own
                // `AuthManager.StorageKey` is internal structure, and listing
                // it as a relationship would bury the real ones.
                guard !TypeName.areTheSameComponent(subject.name, object.name) else { continue }

                let key = Key(from: subject.name, to: object.name, kind: usage.kind, line: usage.line, file: file.path)
                guard seen.insert(key).inserted else { continue }

                // An `extension` of another target's type is compiled into
                // the target that writes it, so the dependency is that one's.
                // Within a target it stays with the type, wherever the
                // extension is kept.
                let writer = resolver.ownership(of: file.path)
                let declarer = resolver.ownership(of: subject.path)
                let crossesTargets = writer.target != nil && declarer.target != nil
                    && writer.target != declarer.target

                // Settled by the file, or by being the only one in the
                // mentioning target. Otherwise the others stay possible.
                let own = writer.target
                let settled = matches.contains { $0.path == file.path }
                    || (own != nil && matches.filter { target(of: $0.path) == own }.count == 1)
                let others = settled ? [] : matches.map(\.path).filter { $0 != object.path }

                found.append(
                    TypeReference(
                        from: subject.name,
                        to: object.name,
                        kind: Self.settled(usage.kind, against: object),
                        file: file.path,
                        line: usage.line,
                        // One declaration carries that name, so the match is
                        // the resolution. Several, and the edge is real but
                        // which same-named type it reaches is a name match —
                        // syntax alone cannot close that, so it is not claimed.
                        support: matches.count == 1 ? .observed : .conventional,
                        fromPath: subject.path,
                        toPath: object.path,
                        extensionOwner: crossesTargets ? writer : nil,
                        otherToPaths: others.isEmpty ? nil : others.sorted()
                    )
                )
            }
        }

        return found.sorted {
            ($0.from, $0.to, $0.file, $0.line) < ($1.from, $1.to, $1.file, $1.line)
        }
    }

    /// Which of several same-named declarations a mention most likely means.
    ///
    /// A type declared in the same file wins, since that is the one in scope
    /// without qualification. Otherwise the first by position, so the answer is
    /// the same on every run and on every machine — the whole point of a
    /// deterministic tool is that two people reading the same code get the same
    /// report.
    static func preferred(_ matches: [TypeDeclaration], declaredIn path: String) -> TypeDeclaration? {
        if let local = matches.first(where: { $0.path == path }) { return local }
        return matches.min { ($0.path, $0.line) < ($1.path, $1.line) }
    }

    /// Closes the one question the grammar leaves open.
    ///
    /// A class's first inherited type may be a superclass or a protocol, and
    /// syntax cannot tell. Once the name is known to be a type this project
    /// declares, it can: a class there is a superclass, and anything else is a
    /// conformance, because only a class can be inherited from.
    static func settled(_ kind: ReferenceKind, against declaration: TypeDeclaration) -> ReferenceKind {
        guard kind == .inheritsOrConforms else { return kind }
        return declaration.kind == .classType ? .inheritance : .conformance
    }

    // MARK: - Roles

    /// What a type is for, and whether the code or the name said so.
    static func role(of declaration: TypeDeclaration, platform: Platform = .iOS) -> (TypeRole, Support) {
        if platform == .android, let role = androidRole(of: declaration) { return role }
        if declaration.hasAttribute("Model") { return (.persistence, .observed) }

        for inherited in declaration.inheritedTypes {
            let name = TypeName.simple(of: inherited)
            if let role = appleConformances[name] { return (role, .observed) }
            if declaration.kind == .classType, let role = appleSuperclasses[name] {
                return (role, .observed)
            }
        }

        // A class inheriting from the project's own `BaseViewController` is a
        // view controller, and syntax cannot follow that name back to UIKit.
        // The superclass's *name* is the evidence, so this is conventional —
        // but it is evidence, and leaving it out would mean a UIKit codebase
        // with one base class reported no controllers at all.
        for inherited in declaration.inheritedTypes
        where TypeName.simple(of: inherited).hasSuffix("ViewController") {
            return (.viewController, .conventional)
        }

        let name = Self.roleName(of: declaration.name)
        for entry in roleSuffixes where name.hasSuffix(entry.suffix) {
            return (entry.role, .conventional)
        }
        return (.other, .undetermined)
    }

    // MARK: Android

    /// Superclasses whose role Android itself establishes.
    static let androidSuperclasses: [String: TypeRole] = [
        "ViewModel": .viewModel, "AndroidViewModel": .viewModel,
        "ComponentActivity": .viewController, "AppCompatActivity": .viewController,
        "FragmentActivity": .viewController, "Activity": .viewController,
        "Fragment": .viewController, "DialogFragment": .viewController,
        "BottomSheetDialogFragment": .viewController,
        "View": .view, "ViewGroup": .view, "FrameLayout": .view, "LinearLayout": .view,
        "ConstraintLayout": .view, "RecyclerView": .view,
        "RoomDatabase": .persistence,
        "Application": .container,
        "Service": .service, "LifecycleService": .service, "BroadcastReceiver": .service,
        "Worker": .service, "CoroutineWorker": .service,
    ]

    /// Annotations that say what a declaration is for.
    static let androidAnnotations: [String: TypeRole] = [
        "Composable": .view,
        "HiltViewModel": .viewModel,
        "Dao": .persistence, "Database": .persistence,
        "Entity": .model,
        "Module": .container, "HiltAndroidApp": .container,
        "AndroidEntryPoint": .viewController,
    ]

    /// Kotlin conventions the shared suffix list does not cover.
    static let androidSuffixes: [(suffix: String, role: TypeRole)] = [
        ("Screen", .view), ("Activity", .viewController), ("Fragment", .viewController),
        ("Dao", .persistence), ("Api", .client), ("Module", .container),
    ]

    static func androidRole(of declaration: TypeDeclaration) -> (TypeRole, Support)? {
        for (annotation, role) in androidAnnotations where declaration.hasAttribute(annotation) {
            return (role, .observed)
        }
        if declaration.kind == .function { return (.other, .undetermined) }
        for inherited in declaration.inheritedTypes {
            if let role = androidSuperclasses[TypeName.simple(of: inherited)] { return (role, .observed) }
        }
        let name = roleName(of: declaration.name)
        for entry in androidSuffixes where name.hasSuffix(entry.suffix) {
            return (entry.role, .conventional)
        }
        return nil
    }

    /// The part of a name the suffix rules should read.
    ///
    /// `ArticleRepositoryProtocol` is a repository; the `Protocol` on the end
    /// says how it is declared, not what it is for. Same for the `Protocols`
    /// and `Type` some codebases use.
    static func roleName(of qualifiedName: String) -> String {
        var name = TypeName.simple(of: qualifiedName)
        for ending in ["Protocol", "Protocols", "Type", "Providing", "Proto"]
        where name.count > ending.count && name.hasSuffix(ending) {
            name = String(name.dropLast(ending.count))
            break
        }
        return name
    }


    // MARK: - Findings

    /// Relationships that usually mean something is wrong, reported without
    /// being judged.
    private func findings(in references: [TypeReference], nodes: [TypeNode]) -> [RelationshipFinding] {
        let byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let moduleRoles = Dictionary(
            inputs.modules.map { ($0.name, $0.role) }, uniquingKeysWith: { first, _ in first }
        )

        var grouped: [Signature: [TypeReference]] = [:]

        for reference in references {
            guard var subject = byID[reference.fromID], let object = byID[reference.toID] else {
                continue
            }
            if let owner = reference.extensionOwner { subject = subject.owned(by: owner) }
            for rule in Self.rules(from: subject, to: object, moduleRoles: moduleRoles) {
                grouped[
                    Signature(rule: rule, subject: subject.id, object: object.id), default: []
                ].append(reference)
            }
        }

        return grouped
            .map { signature, evidence in
                let subject = byID[signature.subject]
                let object = byID[signature.object]
                return RelationshipFinding(
                    rule: signature.rule,
                    subject: signature.subject.name,
                    object: signature.object.name,
                    support: Self.weaker(subject?.roleSupport, object?.roleSupport),
                    evidence: evidence
                )
            }
            .sorted {
                ($0.rule.rawValue, $0.subject, $0.object, $0.evidence.first?.file ?? "")
                    < ($1.rule.rawValue, $1.subject, $1.object, $1.evidence.first?.file ?? "")
            }
    }

    /// Which rules one relationship trips. Usually none.
    static func rules(
        from subject: TypeNode,
        to object: TypeNode,
        moduleRoles: [String: Module.Role]
    ) -> [RelationshipFinding.Rule] {
        var rules: [RelationshipFinding.Rule] = []

        switch (subject.role, object.role) {
        case (.view, .client), (.viewController, .client):
            rules.append(.viewReachesClient)
        case (.view, .repository), (.viewController, .repository):
            rules.append(.viewReachesRepository)
        case (.viewModel, .view), (.viewModel, .viewController):
            rules.append(.viewModelReachesView)
        default:
            break
        }

        if let feature = object.owner.feature {
            if subject.owner.feature == nil,
               let module = subject.owner.module,
               moduleRoles[module] == .core || moduleRoles[module] == .shared
            {
                rules.append(.coreReachesFeature)
            }
            if let subjectFeature = subject.owner.feature, subjectFeature != feature {
                rules.append(.featureReachesFeature)
            }
        }

        return rules
    }

    /// The weaker of two supports, so a finding is only as strong as the
    /// shakier half of it.
    static func weaker(_ first: Support?, _ second: Support?) -> Support {
        let order: [Support] = [.undetermined, .conventional, .observed]
        let firstRank = order.firstIndex(of: first ?? .undetermined) ?? 0
        let secondRank = order.firstIndex(of: second ?? .undetermined) ?? 0
        return order[min(firstRank, secondRank)]
    }

    // MARK: - Keys

    private struct Key: Hashable {
        let from: String
        let to: String
        let kind: ReferenceKind
        let line: Int
        let file: String
    }

    private struct Signature: Hashable {
        let rule: RelationshipFinding.Rule
        let subject: TypeID
        let object: TypeID
    }
}
