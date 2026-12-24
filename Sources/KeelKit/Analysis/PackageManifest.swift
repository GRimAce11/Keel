import Foundation
import SwiftParser
import SwiftSyntax

/// What a `Package.swift` says, read as source rather than run.
///
/// A manifest is a program, and `swift package dump-package` is the only exact
/// account of it. Keel runs no build, so it reads what is written out literally,
/// which is how most manifests are written, and sets `isIncomplete` when some
/// targets are put together in code.
struct PackageManifest {

    struct Target {
        enum Kind: String {
            case target, executableTarget, testTarget, macro, plugin, systemLibrary, binaryTarget

            /// Binary and system targets have no Swift of their own.
            var hasSources: Bool { self != .systemLibrary && self != .binaryTarget }
        }

        let name: String
        let kind: Kind
        let path: String?
        let sources: [String]
        let exclude: [String]
        /// An inline `.swiftLanguageMode` among its settings.
        var languageMode: String?
    }

    struct Platform {
        /// The SDK name, as an Xcode project would write it.
        let sdk: String
        let version: String?
    }

    var name: String?
    /// The language mode the manifest asks for, or else the one its tools
    /// version implies: "6.0" or "5.0".
    var swiftVersion: String?
    var platforms: [Platform] = []
    var targets: [Target] = []
    var dependencies: [PackageDependency] = []
    var products: Set<String> = []
    var isIncomplete = false

    init(source: String) {
        swiftVersion = Self.languageMode(of: source)
        let collector = Collector(viewMode: .sourceAccurate)
        collector.walk(Parser.parse(source: source))

        name = collector.name
        swiftVersion = collector.languageMode ?? swiftVersion
        platforms = collector.platforms
        dependencies = collector.dependencies
        products = collector.products

        // A target's name can also appear as a bare `.target(name:)` in a list
        // of dependencies held in a variable, so the fuller declaration wins.
        var order: [String] = []
        var byName: [String: (target: Target, arguments: Int)] = [:]
        for (target, arguments) in collector.targets {
            if let known = byName[target.name] {
                if arguments > known.arguments { byName[target.name] = (target, arguments) }
            } else {
                order.append(target.name)
                byName[target.name] = (target, arguments)
            }
        }
        targets = order.compactMap { byName[$0]?.target }
        isIncomplete = collector.isIncomplete || source.contains("package.targets")
    }

    private static func languageMode(of source: String) -> String? {
        let firstLine = source.prefix { !$0.isNewline }
        guard let range = firstLine.range(of: #"swift-tools-version:\s*\d+"#, options: .regularExpression),
              let major = Int(firstLine[range].filter(\.isNumber))
        else { return nil }
        return major >= 6 ? "6.0" : "5.0"
    }

    // MARK: - Reading

    private final class Collector: SyntaxVisitor {

        var name: String?
        var platforms: [Platform] = []
        var targets: [(target: Target, arguments: Int)] = []
        var dependencies: [PackageDependency] = []
        var products: Set<String> = []
        var isIncomplete = false
        /// `swiftLanguageModes:` on the package, when it says.
        var languageMode: String?

        private static let sdks = [
            "iOS": "iphoneos", "macOS": "macosx", "tvOS": "appletvos",
            "watchOS": "watchos", "visionOS": "xros",
        ]

        override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
            let arguments = node.arguments

            if let reference = node.calledExpression.as(DeclReferenceExprSyntax.self),
               reference.baseName.text == "Package" {
                readPackage(arguments)
                return .visitChildren
            }

            guard let member = node.calledExpression.as(MemberAccessExprSyntax.self) else {
                return .visitChildren
            }

            switch member.declName.baseName.text {
            case "package":
                readDependency(arguments)
            case "product":
                if let product = string("name", in: arguments) { products.insert(product) }
            case let called:
                // `.plugin(name:targets:)` is a product and `.plugin(name:package:)`
                // a use of one; neither declares a target.
                guard let kind = Target.Kind(rawValue: called),
                      argument("targets", in: arguments) == nil,
                      argument("package", in: arguments) == nil,
                      argument("name", in: arguments) != nil
                else { break }
                guard let target = string("name", in: arguments) else {
                    isIncomplete = true
                    break
                }
                targets.append((
                    Target(
                        name: target,
                        kind: kind,
                        path: string("path", in: arguments),
                        sources: strings("sources", in: arguments),
                        exclude: strings("exclude", in: arguments),
                        languageMode: targetLanguageMode(arguments)
                    ),
                    arguments.count
                ))
            }
            return .visitChildren
        }

        private func readPackage(_ arguments: LabeledExprListSyntax) {
            name = string("name", in: arguments)

            if let list = argument("targets", in: arguments) {
                if let array = list.as(ArrayExprSyntax.self) {
                    if !array.elements.allSatisfy({ $0.expression.is(FunctionCallExprSyntax.self) }) {
                        isIncomplete = true
                    }
                } else {
                    isIncomplete = true
                }
            }

            let modes = argument("swiftLanguageModes", in: arguments)
                ?? argument("swiftLanguageVersions", in: arguments)
            // SwiftPM compiles in the newest mode listed.
            languageMode = modes?.as(ArrayExprSyntax.self)?.elements
                .compactMap { mode($0.expression) }
                .max()

            guard let array = argument("platforms", in: arguments)?.as(ArrayExprSyntax.self) else { return }
            for element in array.elements {
                guard let call = element.expression.as(FunctionCallExprSyntax.self),
                      let member = call.calledExpression.as(MemberAccessExprSyntax.self),
                      let sdk = Self.sdks[member.declName.baseName.text]
                else { continue }
                platforms.append(Platform(sdk: sdk, version: version(call.arguments.first?.expression)))
            }
        }

        /// An inline `.swiftLanguageMode(.v5)` among a target's settings.
        /// Settings held in a variable are not followed.
        private func targetLanguageMode(_ arguments: LabeledExprListSyntax) -> String? {
            guard let settings = argument("swiftSettings", in: arguments)?.as(ArrayExprSyntax.self) else {
                return nil
            }
            for element in settings.elements {
                guard let call = element.expression.as(FunctionCallExprSyntax.self),
                      let name = call.calledExpression.as(MemberAccessExprSyntax.self)?.declName.baseName.text,
                      name == "swiftLanguageMode" || name == "swiftLanguageVersion",
                      let value = call.arguments.first?.expression
                else { continue }
                return mode(value)
            }
            return nil
        }

        /// `.v5` is "5.0"; `.v4_2` is "4.2".
        private func mode(_ expression: ExprSyntax) -> String? {
            guard expression.as(MemberAccessExprSyntax.self)?.declName.baseName.text.hasPrefix("v") == true
            else { return nil }
            return version(expression)
        }

        /// `.v17` is 17.0, `.v10_15` is 10.15, and `"17.4"` is itself.
        private func version(_ expression: ExprSyntax?) -> String? {
            if let literal = expression?.as(StringLiteralExprSyntax.self) {
                return literal.representedLiteralValue
            }
            guard let name = expression?.as(MemberAccessExprSyntax.self)?.declName.baseName.text,
                  name.hasPrefix("v")
            else { return nil }
            let parts = name.dropFirst().split(separator: "_")
            return parts.count == 1 ? "\(parts[0]).0" : parts.joined(separator: ".")
        }

        private func readDependency(_ arguments: LabeledExprListSyntax) {
            if let url = string("url", in: arguments) {
                var name = url.split(separator: "/").last.map(String.init) ?? url
                if name.hasSuffix(".git") { name.removeLast(4) }
                let requirement = arguments.dropFirst().map {
                    ($0.label.map { "\($0.text): " } ?? "") + $0.expression.trimmedDescription
                }.joined(separator: ", ")
                dependencies.append(PackageDependency(
                    name: name, url: url,
                    requirement: requirement.isEmpty ? nil : requirement, isLocal: false
                ))
            } else if let path = string("path", in: arguments) {
                dependencies.append(PackageDependency(
                    name: (path as NSString).lastPathComponent, url: nil, requirement: nil, isLocal: true
                ))
            }
        }

        private func argument(_ label: String, in arguments: LabeledExprListSyntax) -> ExprSyntax? {
            arguments.first { $0.label?.text == label }?.expression
        }

        private func string(_ label: String, in arguments: LabeledExprListSyntax) -> String? {
            argument(label, in: arguments)?.as(StringLiteralExprSyntax.self)?.representedLiteralValue
        }

        private func strings(_ label: String, in arguments: LabeledExprListSyntax) -> [String] {
            guard let array = argument(label, in: arguments)?.as(ArrayExprSyntax.self) else { return [] }
            return array.elements.compactMap {
                $0.expression.as(StringLiteralExprSyntax.self)?.representedLiteralValue
            }
        }
    }
}
