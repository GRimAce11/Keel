import Foundation

/// Reads a Kotlin file into the same `FileAnalysis` the Swift analyzer
/// produces, so everything downstream — the type graph, architecture, rules,
/// `where`, `impact` — works on Android without knowing it is Android.
///
/// The mapping is deliberately literal:
///
/// - `class`, `object` and `data class` are classes; `interface` is a protocol;
///   `enum class` is an enum. A `companion object` is the enclosing class's
///   static side, so what it mentions belongs to that class.
/// - A supertype written with a constructor call, `ViewModel()`, is a
///   superclass; one written without is an interface. Kotlin's grammar settles
///   what Swift's leaves open, so nothing here is `inheritsOrConforms`.
/// - Primary and secondary constructor parameters are initializer dependencies:
///   in Kotlin that is where injection happens, `@Inject constructor(...)`.
/// - A top-level `@Composable` function is recorded as a declaration of its
///   own, kind `.function`. Compose screens are functions, and an Android app
///   whose views were left out would report no presentation layer at all.
/// - An extension function belongs to its receiver type, as a Swift extension
///   belongs to the type it extends.
struct KotlinSourceAnalyzer: Sendable {

    func analyze(fileAt url: URL, relativeTo root: URL) -> FileAnalysis? {
        guard let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let rootPath = root.standardizedFileURL.path + "/"
        let full = url.standardizedFileURL.path
        let path = full.hasPrefix(rootPath) ? String(full.dropFirst(rootPath.count)) : url.lastPathComponent
        return analyze(source: source, path: path)
    }

    func analyze(source: String, path: String) -> FileAnalysis {
        guard let syntax = KotlinSyntax(source: source) else {
            return FileAnalysis(path: path, imports: [], types: [], references: [],
                                functionCount: 0, asyncFunctionCount: 0, throwingFunctionCount: 0)
        }
        var walker = Walker(path: path)
        walker.walkFile(syntax.root)
        var analysis = FileAnalysis(
            path: path,
            imports: walker.imports,
            types: walker.types,
            references: walker.references,
            functionCount: walker.functionCount,
            asyncFunctionCount: walker.asyncFunctionCount,
            throwingFunctionCount: 0
        )
        analysis.ignoreComments = IgnoreComment.find(in: source)
        return analysis
    }
}

// MARK: - Walker

private struct Walker {
    typealias Node = KotlinSyntax.Node

    let path: String
    var imports: [ImportDeclaration] = []
    var types: [TypeDeclaration] = []
    var references: [TypeUsage] = []
    var functionCount = 0
    var asyncFunctionCount = 0
    private var recorded: Set<TypeUsage> = []
    /// `import com.acme.ApiClient as Client`: the file says `Client`, the
    /// project declares `ApiClient`.
    private var aliases: [String: String] = [:]

    init(path: String) { self.path = path }

    mutating func walkFile(_ root: Node) {
        for node in root.namedChildren {
            switch node.type {
            case "import_list":
                for header in node.children(ofType: "import_header") { recordImport(header) }
            case "import_header":
                recordImport(node)
            default:
                walkDeclaration(node, enclosing: [])
            }
        }
    }

    // MARK: Imports

    /// `androidx.lifecycle.ViewModel` imports from the package
    /// `androidx.lifecycle`, which is what the import graph counts. The class
    /// names on the end are dropped: a module is a package, not a type.
    private mutating func recordImport(_ header: Node) {
        guard let identifier = header.child(ofType: "identifier") else { return }
        let parts = identifier.children(ofType: "simple_identifier").map(\.text)
        if let alias = header.child(ofType: "import_alias")?.child(ofType: "type_identifier")?.text,
           let original = parts.last {
            aliases[alias] = original
        }
        var package: [String] = []
        for part in parts {
            if let first = part.first, first.isUppercase { break }
            package.append(part)
        }
        guard !package.isEmpty else { return }
        imports.append(ImportDeclaration(module: package.joined(separator: "."), line: header.line))
    }

    // MARK: Declarations

    private mutating func walkDeclaration(_ node: Node, enclosing: [String]) {
        switch node.type {
        case "ERROR":
            // Code tree-sitter could not fit to the grammar. What it could
            // still parse inside is kept: a file with one odd line should not
            // lose every declaration after it.
            for child in node.namedChildren { walkDeclaration(child, enclosing: enclosing) }
        case "class_declaration", "object_declaration":
            walkType(node, enclosing: enclosing)
        case "function_declaration":
            walkTopLevelFunction(node, enclosing: enclosing)
        case "property_declaration":
            // A top-level property has no type to belong to; only counted.
            break
        default:
            break
        }
    }

    private mutating func walkType(_ node: Node, enclosing: [String]) {
        guard let nameNode = node.child(ofType: "type_identifier") else { return }
        let name = (enclosing + [nameNode.text]).joined(separator: ".")
        let tokens = Set(node.children.filter { !$0.isNamed }.map(\.type))
        let modifiers = Modifiers(node.child(ofType: "modifiers"))

        let kind: TypeDeclaration.Kind
        if tokens.contains("interface") {
            kind = .protocolType
        } else if tokens.contains("enum") || modifiers.classModifiers.contains("enum") {
            kind = .enumeration
        } else {
            kind = .classType
        }

        let body = node.child(ofType: "class_body") ?? node.child(ofType: "enum_class_body")
        var inherited: [String] = []
        for specifier in node.children(ofType: "delegation_specifier") {
            // `ViewModel()` is a superclass call; `Loadable<Profile>` names an
            // interface. `by` delegation names an interface too.
            let isCall = specifier.child(ofType: "constructor_invocation") != nil
            guard let type = specifier.descendants().first(where: { $0.type == "user_type" }) else { continue }
            let written = Self.typeName(of: type)
            inherited.append(written)
            reference(written, from: name, kind: isCall ? .inheritance : .conformance, line: type.line)
            recordTypeArguments(of: type, from: name, kind: .genericConstraint)
        }

        let open = modifiers.inheritance.contains("open") || modifiers.inheritance.contains("abstract")
            || modifiers.classModifiers.contains("sealed")
        types.append(TypeDeclaration(
            name: name,
            kind: kind,
            path: path,
            line: node.line,
            inheritedTypes: inherited,
            attributes: modifiers.annotations,
            accessLevel: modifiers.visibility,
            isFinal: kind == .classType && !open,
            memberCount: body?.namedChildren.count ?? 0
        ))

        if let constructor = node.child(ofType: "primary_constructor") {
            for parameter in constructor.children(ofType: "class_parameter") {
                for type in Self.typeNodes(in: parameter) {
                    recordType(type, from: name, kind: .initializerDependency)
                }
            }
        }

        guard let body else { return }
        walkBody(body, owner: name, enclosing: enclosing + [nameNode.text])
    }

    /// Members of a class, object or companion object.
    private mutating func walkBody(_ body: Node, owner: String, enclosing: [String]) {
        for member in body.namedChildren {
            switch member.type {
            case "class_declaration", "object_declaration":
                walkType(member, enclosing: enclosing)
            case "companion_object":
                // The class's static side: what it mentions is the class's.
                if let companionBody = member.child(ofType: "class_body") {
                    walkBody(companionBody, owner: owner, enclosing: enclosing)
                }
            case "property_declaration":
                walkProperty(member, owner: owner)
            case "function_declaration":
                walkFunction(member, owner: owner)
            case "secondary_constructor":
                if let parameters = member.child(ofType: "function_value_parameters") {
                    for type in Self.typeNodes(in: parameters) {
                        recordType(type, from: owner, kind: .initializerDependency)
                    }
                }
                walkExpressions(member, owner: owner, skipping: ["function_value_parameters"])
            case "anonymous_initializer", "enum_entry":
                walkExpressions(member, owner: owner)
            default:
                break
            }
        }
    }

    private mutating func walkProperty(_ property: Node, owner: String) {
        if let declaration = property.child(ofType: "variable_declaration") {
            for type in Self.typeNodes(in: declaration) {
                recordType(type, from: owner, kind: .propertyType)
            }
        }
        // The initializer and any delegate: `= ProfileMapper()`, `by lazy { }`.
        walkExpressions(property, owner: owner, skipping: ["variable_declaration", "modifiers"])
    }

    private mutating func walkFunction(_ function: Node, owner: String) {
        countFunction(function)
        let (parameters, result) = Self.signature(of: function)
        for type in parameters { recordType(type, from: owner, kind: .parameterType) }
        for type in result { recordType(type, from: owner, kind: .returnType) }
        if let body = function.child(ofType: "function_body") {
            walkExpressions(body, owner: owner)
        }
    }

    /// A top-level function: a composable is a declaration of its own; an
    /// extension function belongs to its receiver; anything else is counted.
    private mutating func walkTopLevelFunction(_ function: Node, enclosing: [String]) {
        let modifiers = Modifiers(function.child(ofType: "modifiers"))
        guard let nameNode = function.child(ofType: "simple_identifier") else { return }

        if let receiver = Self.receiverType(of: function) {
            walkFunction(function, owner: Self.typeName(of: receiver))
            return
        }

        guard modifiers.annotations.contains("Composable"), enclosing.isEmpty else {
            countFunction(function)
            return
        }

        let name = nameNode.text
        types.append(TypeDeclaration(
            name: name,
            kind: .function,
            path: path,
            line: function.line,
            inheritedTypes: [],
            attributes: modifiers.annotations,
            accessLevel: modifiers.visibility,
            isFinal: true,
            memberCount: 0
        ))
        walkFunction(function, owner: name)
    }

    private mutating func countFunction(_ function: Node) {
        functionCount += 1
        if Modifiers(function.child(ofType: "modifiers")).functionModifiers.contains("suspend") {
            asyncFunctionCount += 1
        }
    }

    // MARK: Expressions

    /// What a body mentions: `ProfileMapper.map(...)` reaches a member,
    /// `Profile(id)` constructs, `as Profile` and `<ProfileViewModel>` name a
    /// type. Only capitalised names are kept as candidates; the type graph
    /// keeps the ones that turn out to be the project's own declarations.
    private mutating func walkExpressions(_ root: Node, owner: String, skipping: Set<String> = []) {
        var stack: [Node] = root.namedChildren.reversed()
        while let node = stack.popLast() {
            if skipping.contains(node.type) { continue }
            switch node.type {
            case "class_declaration", "object_declaration", "function_declaration":
                // Local declarations are their own scope; not followed.
                continue
            case "call_expression":
                if let callee = node.namedChildren.first, callee.type == "simple_identifier",
                   Self.isTypeLike(callee.text) {
                    reference(callee.text, from: owner, kind: .constructorReference, line: callee.line)
                }
            case "navigation_expression":
                if let receiver = node.namedChildren.first, receiver.type == "simple_identifier",
                   Self.isTypeLike(receiver.text) {
                    reference(receiver.text, from: owner, kind: .memberReference, line: receiver.line)
                }
            case "user_type":
                recordType(node, from: owner, kind: .typeReference)
                continue
            default:
                break
            }
            stack.append(contentsOf: node.namedChildren.reversed())
        }
    }

    // MARK: Types

    /// Every name a written type mentions: `Map<String, Profile>?` mentions
    /// `Map`, `String` and `Profile`; `Outer.Inner` is one qualified name.
    private mutating func recordType(_ type: Node, from owner: String, kind: ReferenceKind) {
        if type.type == "user_type" {
            reference(Self.typeName(of: type), from: owner, kind: kind, line: type.line)
            recordTypeArguments(of: type, from: owner, kind: kind)
            return
        }
        for user in type.descendants(where: { $0.type != "user_type" }) where user.type == "user_type" {
            recordType(user, from: owner, kind: kind)
        }
    }

    private mutating func recordTypeArguments(of type: Node, from owner: String, kind: ReferenceKind) {
        for arguments in type.children(ofType: "type_arguments") {
            for user in arguments.descendants(where: { $0.type != "user_type" }) where user.type == "user_type" {
                recordType(user, from: owner, kind: kind)
            }
        }
    }

    private mutating func reference(_ name: String, from owner: String, kind: ReferenceKind, line: Int) {
        let name = aliases[name] ?? name
        guard !name.isEmpty, name != owner else { return }
        let usage = TypeUsage(owner: owner, referenced: name, kind: kind, line: line)
        if recorded.insert(usage).inserted { references.append(usage) }
    }

    // MARK: Helpers

    /// `Outer.Inner` from a `user_type`, without its type arguments.
    static func typeName(of userType: Node) -> String {
        userType.children(ofType: "type_identifier").map(\.text).joined(separator: ".")
    }

    /// The written types in a declaration, outermost only.
    static func typeNodes(in node: Node) -> [Node] {
        node.namedChildren.filter { ["user_type", "nullable_type", "function_type", "parenthesized_type"].contains($0.type) }
    }

    /// Parameter types, and the return type, of a function.
    static func signature(of function: Node) -> (parameters: [Node], result: [Node]) {
        var parameters: [Node] = []
        if let list = function.child(ofType: "function_value_parameters") {
            for parameter in list.children(ofType: "parameter") {
                parameters += typeNodes(in: parameter)
            }
        }
        // The return type follows the parameter list.
        var result: [Node] = []
        var afterParameters = false
        for child in function.namedChildren {
            if child.type == "function_value_parameters" { afterParameters = true; continue }
            if afterParameters, ["user_type", "nullable_type", "function_type"].contains(child.type) {
                result.append(child)
            }
        }
        return (parameters, result)
    }

    /// `fun Profile.toDto()` has a receiver: a type written before the name.
    static func receiverType(of function: Node) -> Node? {
        for child in function.namedChildren {
            if child.type == "simple_identifier" { return nil }
            if child.type == "user_type" { return child }
            if child.type == "nullable_type", let inner = child.child(ofType: "user_type") { return inner }
        }
        return nil
    }

    /// `Profile`, not `profile` or `MAX_SIZE`. A Kotlin constant is
    /// conventionally upper snake case; a type is not.
    static func isTypeLike(_ name: String) -> Bool {
        guard let first = name.first, first.isUppercase else { return false }
        return name.contains(where: \.isLowercase)
    }
}

// MARK: - Modifiers

private struct Modifiers {
    var annotations: [String] = []
    var visibility: String?
    var classModifiers: Set<String> = []
    var inheritance: Set<String> = []
    var functionModifiers: Set<String> = []

    init(_ node: KotlinSyntax.Node?) {
        guard let node else { return }
        for modifier in node.namedChildren {
            switch modifier.type {
            case "annotation":
                // `@Composable`, `@HiltViewModel`, `@Entity(tableName = "x")`.
                if let type = modifier.descendants().first(where: { $0.type == "user_type" }) {
                    annotations.append(type.children(ofType: "type_identifier").map(\.text).last ?? type.text)
                }
            case "visibility_modifier":
                visibility = modifier.text
            case "class_modifier":
                classModifiers.insert(modifier.text)
            case "inheritance_modifier":
                inheritance.insert(modifier.text)
            case "function_modifier":
                functionModifiers.insert(modifier.text)
            default:
                break
            }
        }
    }
}
