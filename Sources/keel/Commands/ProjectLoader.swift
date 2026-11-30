import ArgumentParser
import Foundation
import KeelKit

/// The scan and the JSON every query command shares.
enum ProjectLoader {
    static func load(_ path: String?, platform: Platform? = nil) throws -> ProjectModel {
        let root = URL(fileURLWithPath: path ?? FileManager.default.currentDirectoryPath)
        do {
            return try ProjectScanner(root: root, platform: platform).scan()
        } catch let error as ProjectScanner.ScanError {
            Console.shared.error(error.description)
            throw ExitCode.failure
        }
    }

    static func printJSON<Value: Encodable>(_ value: Value) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(value), as: UTF8.self))
    }
}
