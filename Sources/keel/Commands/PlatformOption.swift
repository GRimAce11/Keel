import ArgumentParser
import KeelKit

extension Platform: ExpressibleByArgument {}

/// `--platform ios|android`, for a folder that holds both kinds of project.
///
/// On macOS Keel reads both: an Xcode project if there is one, otherwise a
/// Gradle one, unless this says which. On Linux it reads Android only. An iOS
/// project needs Apple's platform to build and run, and the Linux build exists
/// for Android developers, so it never reads one and says so plainly.
struct PlatformOption: ParsableArguments {
    @Option(name: .customLong("platform"), help: "ios or android. Needed only where a folder holds both. On Linux, android only.")
    var platform: Platform?

    /// The platform to scan for, after the host has had its say.
    func resolved() throws -> Platform? {
        #if os(macOS)
        return platform
        #else
        if platform == .iOS {
            Console.shared.error(HostPlatforms.iOSNeedsMac)
            throw ExitCode.failure
        }
        return .android
        #endif
    }
}

enum HostPlatforms {
    static let iOSNeedsMac = "Reading iOS projects needs macOS. On Linux, Keel reads Android projects."

    static var readsIOS: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    /// For commands that only make sense for iOS: `new`, `add`.
    static func requireMac(_ what: String) throws {
        #if !os(macOS)
        Console.shared.error("\(what) generates Xcode projects, which need macOS. On Linux, Keel reads Android projects.")
        throw ExitCode.failure
        #endif
    }
}
