import ArgumentParser
import Foundation
import KeelKit

struct New: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "new",
        abstract: "Create a new iOS or Android project.",
        discussion: """
            Run with no flags to be asked which platform, then about each \
            component:

              keel new MyApp

            Or take every default without being asked, for CI and scripts:

              keel new MyApp --yes
              keel new MyApp --platform android --yes

            On Linux it creates Android projects only.
            """
    )

    @Argument(help: "Name of the project.")
    var name: String

    @Option(name: .customLong("platform"), help: "ios or android. Asked when omitted; iOS when nobody can answer.")
    var platform: Platform?

    @Option(
        name: .customLong("bundle-id"),
        help: ArgumentHelp("Bundle identifier or package prefix. The project name is appended.", valueName: "prefix")
    )
    var bundleIdentifierPrefix: String?

    @Option(
        name: .customLong("ios"),
        help: ArgumentHelp("Minimum iOS version.", valueName: "version")
    )
    var minimumIOSVersion: String?

    @Option(
        name: .customLong("min-sdk"),
        help: ArgumentHelp("Minimum Android API level.", valueName: "level")
    )
    var minimumSDK: String?

    @Option(
        name: [.customShort("o"), .customLong("output")],
        help: ArgumentHelp("Directory to create the project in.", valueName: "path")
    )
    var output: String?

    @Flag(name: [.customShort("y"), .customLong("yes")], help: "Accept every default without asking.")
    var assumeDefaults = false

    @Flag(name: .customLong("no-git"), help: "Skip initialising a git repository.")
    var noGit = false

    @Flag(name: .customLong("minimal"), help: "App skeleton only — no optional components.")
    var minimal = false

    @Flag(name: .customLong("no-networking"), help: "Skip the networking layer.")
    var noNetworking = false

    @Flag(name: .customLong("no-dependency-injection"), help: "Skip the DI container.")
    var noDependencyInjection = false

    @Flag(name: .customLong("no-persistence"), help: "Skip persistence.")
    var noPersistence = false

    @Flag(name: .customLong("no-authentication"), help: "Skip authentication.")
    var noAuthentication = false

    @Flag(name: .customLong("no-keychain"), help: "Skip Keychain (Android: Keystore) storage.")
    var noKeychain = false

    @Flag(name: .customLong("no-localization"), help: "Skip localization.")
    var noLocalization = false

    @Flag(name: .customLong("no-testing"), help: "Skip the unit test target.")
    var noTesting = false

    @Flag(name: .customLong("no-design-system"), help: "Skip the design system.")
    var noDesignSystem = false

    @Flag(name: .customLong("no-example-feature"), help: "Skip the example feature.")
    var noExampleFeature = false

    func run() throws {
        let console = Console.shared
        let requestedPlatform = try resolvedPlatform(console: console)

        let projectName: ProjectName
        do {
            projectName = try ProjectName(name)
        } catch let error as ProjectName.ValidationError {
            console.error(error.description)
            throw ExitCode.failure
        }

        if projectName.wasSanitized {
            console.warn("Using \"\(projectName.raw)\" as the project name (from \"\(projectName.original)\").")
        }

        // Checked before a single question is asked. The generator refuses to
        // write into a directory that already exists, and discovering that
        // after nine prompts wastes every one of them.
        let projectDirectory = destinationDirectory
            .appendingPathComponent(projectName.raw, isDirectory: true)
        if FileManager.default.fileExists(atPath: projectDirectory.path) {
            console.error(ProjectGenerator.GenerationError.destinationExists(projectDirectory).description)
            throw ExitCode.failure
        }

        // Nobody is there to answer a piped or CI invocation, and blocking on
        // readLine would hang it rather than fail it.
        let answers: any AnswerProvider = (assumeDefaults || !InteractivePrompt.isAvailable)
            ? DefaultAnswers()
            : InteractivePrompt(console: console)

        let configuration = Interview(answers: answers, console: console).run(
            name: projectName,
            bundleIdentifierPrefix: bundleIdentifierPrefix,
            minimumIOSVersion: minimumIOSVersion,
            preselected: preselectedComponents(),
            platform: requestedPlatform,
            minimumSDK: minimumSDK
        )

        if let problem = configuration.validationError {
            console.error(problem)
            throw ExitCode.failure
        }

        report(configuration, console: console)
        try generate(configuration, console: console)
    }

    /// The platform the flags and the host settle on, or nil to ask.
    /// `--ios` and `--min-sdk` each say which one is meant.
    private func resolvedPlatform(console: Console) throws -> Platform? {
        let contradiction: String? =
            if minimumIOSVersion != nil, minimumSDK != nil {
                "--ios and --min-sdk belong to different platforms. Pass one."
            } else if platform == .android, minimumIOSVersion != nil {
                "--ios does not apply to an Android project. Use --min-sdk."
            } else if platform == .iOS, minimumSDK != nil {
                "--min-sdk does not apply to an iOS project. Use --ios."
            } else {
                nil
            }
        if let contradiction {
            console.error(contradiction)
            throw ExitCode.failure
        }

        let implied = platform
            ?? (minimumIOSVersion != nil ? .iOS : minimumSDK != nil ? .android : nil)
        #if os(macOS)
        return implied
        #else
        if implied == .iOS {
            console.error("iOS projects need macOS. On Linux, `keel new` creates Android projects.")
            throw ExitCode.failure
        }
        return .android
        #endif
    }

    /// Where the project folder will be created.
    private var destinationDirectory: URL {
        URL(
            fileURLWithPath: output ?? FileManager.default.currentDirectoryPath
        ).standardizedFileURL
    }

    private func generate(_ configuration: ProjectConfiguration, console: Console) throws {
        do {
            let generator = try ProjectGenerator(configuration: configuration, console: console)
            // Checked again inside, because the directory can appear between
            // the question and the answer.
            let outcome = try generator.generate(in: destinationDirectory, initializeGit: !noGit)

            console.success("Wrote \(outcome.fileCount) files")
            if outcome.didInitializeGitRepository {
                console.success("Initialized git repository")
            }

            let path = outcome.projectDirectory.path.replacingOccurrences(
                of: FileManager.default.currentDirectoryPath + "/",
                with: ""
            )
            console.write()
            console.success("\(configuration.name.raw) is ready.")
            console.write()
            console.write("  cd \(path)")
            if configuration.platform == .android {
                console.write("  ./gradlew assembleDebug   # or open the folder in Android Studio")
            } else {
                console.write("  open \(configuration.name.raw).xcodeproj")
            }
            console.write()

        } catch let error as ProjectGenerator.GenerationError {
            console.error(error.description)
            throw ExitCode.failure
        } catch let error as TemplateCatalog.CatalogError {
            console.error(error.description)
            throw ExitCode.failure
        }
    }

    /// Flags resolve to explicit answers; anything not named on the command
    /// line is left out so the interview asks about it.
    private func preselectedComponents() -> [Component: Bool] {
        if minimal {
            return Dictionary(uniqueKeysWithValues: Component.allCases.map { ($0, false) })
        }

        let disabled: [Component: Bool] = [
            .networking: noNetworking,
            .dependencyInjection: noDependencyInjection,
            .persistence: noPersistence,
            .authentication: noAuthentication,
            .keychain: noKeychain,
            .localization: noLocalization,
            .testing: noTesting,
            .designSystem: noDesignSystem,
            .exampleFeature: noExampleFeature,
        ]

        return disabled.filter(\.value).mapValues { _ in false }
    }

    private func report(_ configuration: ProjectConfiguration, console: Console) {
        // Dependency resolution may have dropped something that was asked for.
        // Say so before anything is written, not after.
        for adjustment in configuration.adjustments {
            console.warn("Skipping \(adjustment.component.title) — \(adjustment.reason).")
        }

        console.heading("Configuration")
        console.detail("Platform          \(configuration.platform.displayName)")
        console.detail("Name              \(configuration.name.raw)")
        if configuration.platform == .android {
            console.detail("Package           \(configuration.bundleIdentifier)")
            console.detail("Minimum SDK       \(configuration.minimumSDK)")
        } else {
            console.detail("Bundle identifier \(configuration.bundleIdentifier)")
            console.detail("Minimum iOS       \(configuration.minimumIOSVersion)")
        }

        let included = Component.allCases
            .filter(configuration.includes)
            .map { $0.title(for: configuration.platform) }
        console.detail("Components        \(included.isEmpty ? "none" : included.joined(separator: ", "))")
        console.write()
    }
}
