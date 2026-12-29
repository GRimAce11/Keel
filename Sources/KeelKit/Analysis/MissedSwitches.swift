/// Switches left behind when an enum gains a case.
///
/// The compiler reports these, but only after a build. Without type checking
/// the enum a `switch` is over is not written down, so this stays quiet unless
/// one enum fits: the switch names every case the enum had before, has no
/// `default`, and no other enum in the project has all the cases it names.
public struct MissedSwitch: Sendable, Equatable {
    public let enumName: String
    public let missing: [String]
    public let path: String
    public let line: Int

    public static func find(before: SourceAnalysis, after: SourceAnalysis) -> [MissedSwitch] {
        let old = unique(before)
        let new = unique(after)
        let all = after.files.flatMap(\.enums)

        let grown = new.compactMap { name, cases -> (name: String, old: Set<String>, new: Set<String>)? in
            guard let earlier = old[name], !cases.subtracting(earlier).isEmpty else { return nil }
            return (name, earlier, cases)
        }.sorted { $0.name < $1.name }
        guard !grown.isEmpty else { return [] }

        var found: [MissedSwitch] = []
        for exhaustive in after.files.flatMap(\.exhaustiveSwitches) {
            for candidate in grown {
                var named = Set(exhaustive.cases)
                if exhaustive.namesNone == true, candidate.new.contains("none") { named.insert("none") }
                let added = candidate.new.subtracting(candidate.old)
                let missing = added.subtracting(named)
                guard !missing.isEmpty,
                      named.isSubset(of: candidate.new),
                      // Every case that was there before: it compiled.
                      candidate.old.intersection(candidate.new).isSubset(of: named)
                else { continue }

                let simple = String(candidate.name.split(separator: ".").last ?? "")
                if !exhaustive.qualifiers.isEmpty {
                    guard exhaustive.qualifiers.allSatisfy({ $0 == simple }) else { continue }
                } else {
                    // `Result` is everywhere and is not declared here.
                    guard named != ["success", "failure"],
                          all.filter({ named.isSubset(of: $0.cases) }).count == 1
                    else { continue }
                }
                found.append(MissedSwitch(
                    enumName: candidate.name,
                    missing: missing.sorted(),
                    path: exhaustive.path,
                    line: exhaustive.line
                ))
            }
        }
        return found.sorted { ($0.path, $0.line) < ($1.path, $1.line) }
    }

    /// Enums declared under a name once. Two of one name cannot be told apart
    /// across revisions.
    private static func unique(_ analysis: SourceAnalysis) -> [String: Set<String>] {
        Dictionary(grouping: analysis.files.flatMap(\.enums), by: \.name)
            .compactMapValues { $0.count == 1 ? Set($0[0].cases) : nil }
    }
}
