import ArgumentParser
import KeelKit

extension Platform: ExpressibleByArgument {}

/// `--platform ios|android`, for a folder that holds both kinds of project.
/// Without it Keel reads an Xcode project if there is one, and a Gradle one
/// otherwise.
struct PlatformOption: ParsableArguments {
    @Option(name: .customLong("platform"), help: "ios or android. Needed only where a folder holds both.")
    var platform: Platform?
}
