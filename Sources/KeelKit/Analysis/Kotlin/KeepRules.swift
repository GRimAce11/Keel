import Foundation

/// A `-keep` rule that keeps a class but, under AGP 9, no longer its
/// constructor. Code that creates the class by reflection then fails, in the
/// minified release build only.
public struct KeepRuleRisk: Codable, Sendable, Equatable {
    public let path: String
    public let line: Int
    public let rule: String
}

/// Reads R8 configuration as text, as `GradleProject` reads build scripts.
enum KeepRules {

    /// Nothing unless the build uses AGP 9 or later, minifies, and has not
    /// switched the old behaviour back on.
    static func risks(at root: URL, modules: [String]) -> [KeepRuleRisk] {
        func read(_ path: String) -> String? {
            try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        let builds = modules.flatMap { ["\($0)/build.gradle.kts", "\($0)/build.gradle"] }.compactMap(read)
        let rootBuilds = ["build.gradle.kts", "build.gradle", "settings.gradle.kts", "settings.gradle"]
            .compactMap(read)

        guard let major = pluginMajorVersion(
                  catalog: read("gradle/libs.versions.toml") ?? "",
                  builds: rootBuilds + builds
              ), major >= 9,
              builds.contains(where: minifies),
              !optsOut(read("gradle.properties") ?? "")
        else { return [] }

        return modules.flatMap { module -> [KeepRuleRisk] in
            ruleFiles(in: root.appendingPathComponent(module)).flatMap { file -> [KeepRuleRisk] in
                let path = "\(module)/\(file)"
                return read(path).map { classOnlyRules(in: $0, path: path) } ?? []
            }
        }
    }

    /// `.pro` files in the module's folder, and the `.keep` files AGP 9
    /// combines from `src/<set>/keepRules`.
    static func ruleFiles(in module: URL) -> [String] {
        func contents(_ path: String) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(
                atPath: module.appendingPathComponent(path).path)) ?? []).sorted()
        }
        return contents(".").filter { $0.hasSuffix(".pro") }
            + contents("src").flatMap { set in
                contents("src/\(set)/keepRules")
                    .filter { $0.hasSuffix(".keep") }
                    .map { "src/\(set)/keepRules/\($0)" }
            }
    }

    /// The major version of the Android Gradle plugin, from the version
    /// catalog or a literal `version "9.0.0"` in a build script.
    static func pluginMajorVersion(catalog: String, builds: [String]) -> Int? {
        let plugin = #"com\.android\.(?:application|library)"#
        let literal = builds.compactMap {
            GradleProject.firstMatch(plugin + #"["']\)?\s*version\s*\(?\s*["'](\d+)\."#, in: $0)
        }.first
        if let literal { return Int(literal) }

        guard let entry = catalog.split(separator: "\n").map(String.init).first(where: {
            GradleProject.firstMatch("(" + plugin + ")", in: $0) != nil
        }) else { return nil }
        if let inline = GradleProject.firstMatch(#"version\s*=\s*["'](\d+)\."#, in: entry) {
            return Int(inline)
        }
        guard let reference = GradleProject.firstMatch(#"version\.ref\s*=\s*["']([^"']+)["']"#, in: entry)
        else { return nil }
        return VersionCatalog(text: catalog).version(named: reference)
            .flatMap { Int($0.prefix { $0 != "." }) }
    }

    /// `isMinifyEnabled = true`, or AGP 9's `optimization { enable = true }`.
    static func minifies(_ build: String) -> Bool {
        [
            #"(?m)^\s*(?:isMinifyEnabled|minifyEnabled)\s*=?\s*(true)\b"#,
            #"\boptimization\s*\{[^{}]*?\benable\s*=?\s*(true)\b"#,
        ].contains { GradleProject.firstMatch($0, in: build) != nil }
    }

    static func optsOut(_ properties: String) -> Bool {
        GradleProject.firstMatch(
            #"(?m)^\s*android\.r8\.strictFullModeForKeepRules\s*=\s*(false)\b"#, in: properties
        ) != nil
    }

    /// `-keep class A` with no member block. A rule with a block is left
    /// alone, as are `-keepnames` and `-keepclassmembers`: Android's notes
    /// describe the change for the class-only `-keep`.
    static func classOnlyRules(in text: String, path: String) -> [KeepRuleRisk] {
        var directives: [(line: Int, text: String)] = []
        var depth = 0
        for (index, raw) in text.components(separatedBy: "\n").enumerated() {
            let line = raw.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if depth == 0, line.hasPrefix("-") || directives.isEmpty {
                directives.append((index + 1, line))
            } else {
                directives[directives.count - 1].text += " " + line
            }
            depth += line.filter { $0 == "{" }.count - line.filter { $0 == "}" }.count
        }

        return directives.compactMap { directive in
            guard GradleProject.firstMatch(#"^(-keep)(?:\s*,\s*\w+)*\s"#, in: directive.text) != nil,
                  !directive.text.contains("{"),
                  // Libraries' boilerplate for names only; a class R8 may
                  // remove altogether is not one it was asked to construct.
                  !directive.text.contains("allowshrinking"),
                  GradleProject.firstMatch(#"(?:^|\s|!)(class)\s"#, in: directive.text) != nil
            else { return nil }
            return KeepRuleRisk(path: path, line: directive.line, rule: directive.text)
        }
    }
}
