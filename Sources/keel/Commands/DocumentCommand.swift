import ArgumentParser
import Foundation
import KeelKit

struct Document: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "document",
        abstract: "Generate PROJECT.md from an existing iOS project.",
        discussion: """
            Writes what static analysis found — structure, targets, \
            dependencies and the architecture it implies — with the evidence \
            behind each conclusion. No build, no network, no AI, and nothing \
            in the output that could not be derived from the project itself.
            """
    )

    @Argument(help: "Project directory. Defaults to the working directory.")
    var path: String?

    @OptionGroup var platformOption: PlatformOption

    @Option(name: .shortAndLong, help: "Where to write. Defaults to PROJECT.md in the project.")
    var output: String?

    @Flag(name: .customLong("stdout"), help: "Print the document instead of writing a file.")
    var toStandardOutput = false

    @Flag(name: .shortAndLong, help: "Overwrite a file Keel did not write.")
    var force = false

    @Flag(name: .customLong("ai"), help: "Add an interpretation from the agent you selected.")
    var useAI = false

    @Flag(name: .customLong("no-ai"), help: "Guarantee no agent runs, whatever is configured.")
    var noAI = false

    @Flag(name: .customLong("check"), help: "Report whether PROJECT.md is out of date, and write nothing.")
    var checkOnly = false

    @Flag(name: .customLong("update"), help: "Regenerate PROJECT.md. The default behaviour, named for scripts.")
    var update = false

    @Flag(name: .customLong("show-prompt"), help: "Print what --ai would send, and send nothing.")
    var showPrompt = false

    func run() throws {
        let console = Console.shared

        // Asking for both is a contradiction, and guessing which was meant is
        // exactly the wrong instinct for a flag about permission.
        if useAI && noAI {
            console.error("--ai and --no-ai contradict each other.")
            throw ExitCode.failure
        }
        if checkOnly && update {
            console.error("--check and --update contradict each other.")
            throw ExitCode.failure
        }

        let root = URL(fileURLWithPath: path ?? FileManager.default.currentDirectoryPath)

        let model: ProjectModel
        do {
            model = try ProjectScanner(root: root, platform: try platformOption.resolved()).scan()
        } catch let error as ProjectScanner.ScanError {
            console.error(error.description)
            throw ExitCode.failure
        }

        if showPrompt {
            print(DocumentationPrompt(model: model).text())
            return
        }

        if checkOnly {
            try reportFreshness(of: model, console: console)
            return
        }

        let markdown = ProjectDocument(
            model: model,
            interpretation: try interpretationIfWanted(for: model, console: console)
        ).markdown()

        if toStandardOutput {
            print(markdown, terminator: "")
            return
        }

        let destination = output.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: model.rootPath).appendingPathComponent("PROJECT.md")

        try guardAgainstOverwriting(destination, console: console)

        do {
            try markdown.write(to: destination, atomically: true, encoding: .utf8)
        } catch {
            console.error("Could not write \(destination.path): \(error.localizedDescription)")
            throw ExitCode.failure
        }

        console.success("Wrote \(displayPath(of: destination, from: model))")
        console.detail(model.architecture.summary)
    }

    // MARK: - Freshness

    /// Compares the document on disk against the project as it is now.
    ///
    /// Never writes, so it is safe in CI as a gate. A document with no
    /// fingerprint — hand-written, or from a Keel too old to leave one — gets
    /// "cannot tell" rather than a guess dressed as a verdict.
    private func reportFreshness(of model: ProjectModel, console: Console) throws {
        let destination = output.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: model.rootPath).appendingPathComponent("PROJECT.md")
        let name = destination.lastPathComponent

        guard let existing = try? String(contentsOf: destination, encoding: .utf8) else {
            console.error("\(name) does not exist yet.")
            console.detail("Run `keel document` to write it.")
            throw ExitCode.failure
        }

        guard let previous = DocumentFingerprint.extract(from: existing) else {
            console.warn("\(name) carries no record of what it described.")
            console.detail(
                ProjectDocument.isGenerated(existing)
                    ? "It was written by a version of Keel that did not leave one."
                    : "It was not written by Keel, so there is nothing to compare."
            )
            console.detail("Keel cannot tell whether it is current.")
            throw ExitCode.failure
        }

        let changes = previous.changes(to: DocumentFingerprint(model: model))
        guard !changes.isEmpty else {
            console.success("\(name) is up to date.")
            return
        }

        console.failure("\(name) is out of date.")
        console.write()
        for change in changes {
            console.detail(change)
        }
        console.write()
        console.detail("Run `keel document` to bring it up to date.")
        throw ExitCode.failure
    }

    // MARK: - Whether to ask at all

    /// Decides whether an agent runs, before any of it happens.
    ///
    /// Precedence is flags, then the user's mode, then the project's — and a
    /// project may only ever lower it. `--no-ai` is absolute: it is the flag
    /// someone reaches for when they need to be certain, and a guarantee with
    /// an exception is not one.
    private func interpretationIfWanted(
        for model: ProjectModel,
        console: Console
    ) throws -> ProjectDocument.Interpretation? {
        if noAI { return nil }
        if useAI { return try interpretation(for: model, console: console) }

        let policy = AIPolicy.resolve(
            configuration: AgentStore().load(),
            project: ProjectAIConfiguration.load(from: URL(fileURLWithPath: model.rootPath))
        )
        guard policy.selection != nil else { return nil }

        switch policy.mode {
        case .never:
            return nil

        case .always:
            return try interpretation(for: model, console: console)

        case .ask:
            // Nobody to ask means the answer is no. Blocking on a prompt in CI
            // would hang a build rather than fail it.
            guard InteractivePrompt.isAvailable else {
                console.detail("AI mode is ask, but nothing is attached to answer. Skipping.")
                return nil
            }
            let agent = policy.selection.map {
                Agent.known(id: $0.agentID)?.name ?? $0.agentID
            } ?? "the selected agent"
            guard InteractivePrompt(console: console).confirm(
                "Ask \(agent) to interpret these facts?",
                detail: "sends the analysis, not your code",
                default: false
            ) else { return nil }
            return try interpretation(for: model, console: console)
        }
    }

    // MARK: - Interpretation

    /// Asks the selected agent to describe the project, and treats anything it
    /// cannot do as a missing paragraph rather than a failed command.
    ///
    /// The document is the thing being produced. Losing it because a network
    /// call failed would punish someone for asking for a bonus, so an agent
    /// that errors costs the overview and nothing else.
    private func interpretation(
        for model: ProjectModel,
        console: Console
    ) throws -> ProjectDocument.Interpretation? {
        let provider: CommandLineAgent
        do {
            provider = try CommandLineAgent.resolve()
        } catch let error as AIError {
            // No agent selected is a mistake worth stopping for: the user asked
            // for something Keel cannot do, and writing the plain document
            // instead would quietly ignore the flag.
            console.error(error.description)
            throw ExitCode.failure
        }

        let name = Agent.known(id: provider.selection.agentID)?.name
            ?? provider.selection.agentID

        console.step("Asking \(name) to interpret the facts")
        console.detail("Runs    \(provider.invocation)")
        // Worth stating plainly: this is the one command that sends anything
        // anywhere, and what it sends is the analysis, not the code.
        console.detail("Sends   the facts in this document — no source code")

        let reply: String
        do {
            reply = try provider.complete(prompt: DocumentationPrompt(model: model).text())
        } catch let error as AIError {
            console.warn("No interpretation: \(error.description)")
            console.detail("The rest of the document is unaffected.")
            return nil
        }

        // Keel validates the shape before anything reaches the document, then
        // checks that every type-shaped name in it is one the project actually
        // contains. An agent that ignored the format costs its section; one
        // that invented a type loses the sentence it invented it in.
        do {
            let parsed = try ProjectInterpretation.parse(reply)
            let verified = parsed.verified(against: model.vocabulary)

            let dropped = parsed.itemCount - verified.itemCount
            if dropped > 0 {
                console.warn(
                    "Dropped \(dropped) \(dropped == 1 ? "statement" : "statements") "
                    + "naming something this project does not contain."
                )
            }
            guard !verified.isEmpty else {
                console.warn("No interpretation: nothing in the reply survived checking.")
                console.detail("The rest of the document is unaffected.")
                return nil
            }
            return ProjectDocument.Interpretation(fields: verified, agentName: name)
        } catch let error as ProjectInterpretation.ParseError {
            console.warn("No interpretation: \(error.description)")
            console.detail("The rest of the document is unaffected.")
            return nil
        }
    }

    // MARK: - Overwriting

    /// Keel replaces its own output without asking, and refuses to replace
    /// anyone else's.
    ///
    /// Regenerating a document is routine and should not need a flag. Silently
    /// destroying a `PROJECT.md` someone wrote by hand is a different act, and
    /// the marker Keel leaves in its own files is what tells the two apart.
    private func guardAgainstOverwriting(_ destination: URL, console: Console) throws {
        guard let existing = try? String(contentsOf: destination, encoding: .utf8) else { return }
        guard !ProjectDocument.isGenerated(existing), !force else { return }

        console.error("\(destination.lastPathComponent) already exists and was not written by Keel.")
        console.detail("Pass --force to overwrite it, or --output to write somewhere else.")
        throw ExitCode.failure
    }

    private func displayPath(of destination: URL, from model: ProjectModel) -> String {
        let prefix = model.rootPath + "/"
        return destination.path.hasPrefix(prefix)
            ? String(destination.path.dropFirst(prefix.count))
            : destination.path
    }
}
