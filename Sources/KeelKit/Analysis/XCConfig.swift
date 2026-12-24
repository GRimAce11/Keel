import Foundation

/// Reads one setting from an `.xcconfig` and the files it includes.
///
/// Conditional assignments (`KEY[sdk=…]`) and values built from other
/// variables are not followed: they give no single answer.
enum XCConfig {

    static func value(of key: String, in file: URL) -> String? {
        var seen: Set<String> = []
        return value(of: key, in: file, seen: &seen)
    }

    /// Later lines win, and an include counts as written where it stands.
    private static func value(of key: String, in file: URL, seen: inout Set<String>) -> String? {
        guard seen.insert(file.standardizedFileURL.path).inserted,
              let source = try? String(contentsOf: file, encoding: .utf8)
        else { return nil }

        var found: String?
        for line in source.split(whereSeparator: \.isNewline) {
            let text = (line.components(separatedBy: "//").first ?? "").trimmingCharacters(in: .whitespaces)

            if text.hasPrefix("#include") {
                let parts = text.split(separator: "\"")
                guard parts.count > 1 else { continue }
                let included = URL(fileURLWithPath: String(parts[1]), relativeTo: file.deletingLastPathComponent())
                found = value(of: key, in: included, seen: &seen) ?? found
                continue
            }

            let sides = text.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard sides.count == 2, sides[0] == key, !sides[1].contains("$(") else { continue }
            found = sides[1].trimmingCharacters(in: CharacterSet(charactersIn: "; "))
        }
        return found
    }
}
