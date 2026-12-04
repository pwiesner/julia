import Foundation

/// Asks Claude Code for a short tmux window name, through the user's own
/// `claude` install and login (`claude -p`). Slow next to the local
/// suggestions — a couple of seconds — so it only runs when asked.
///
/// The run is kept out of the way: hooks off, so beeper never sees a
/// session that julia would then list; no tools, no MCP servers, no
/// saved transcript; started in the temporary directory so no project's
/// CLAUDE.md is pulled in.
enum ClaudeNamingService {
    /// Where claude is installed: the native installer's location first,
    /// then Homebrew. Finder-launched apps get no PATH to search.
    static func installedPath() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static let instructions = """
        You name tmux windows. Reply with only the name: 1 to 3 lowercase \
        words, no quotes, no punctuation, no explanation. Name what the \
        work in the window is about, not the tools it uses.
        """

    /// What Claude is told about the window: everything julia knows that
    /// says what the work is, plus the bottom of the screen, which is
    /// usually the most recent exchange.
    static func context(for window: TmuxWindow, screen: String) -> String {
        let facts: [(String, String?)] = [
            ("Project", window.worktree?.project ?? window.projectName),
            ("Worktree", window.worktree?.name),
            ("Worktree note", window.gitDescription),
            ("Branch", window.gitBranch),
            ("Running", window.foregroundCommandLine ?? window.commandLabel),
            ("Claude's task title", window.titleTask),
            ("Last prompt", window.agentTask)
        ]
        let known = facts.compactMap { label, value in value.map { "\(label): \($0)" } }
        let tail = screen
            .split(separator: "\n", omittingEmptySubsequences: false)
            .suffix(screenLines)
            .joined(separator: "\n")
        return (known + ["", "Bottom of the window's screen:", tail]).joined(separator: "\n")
    }

    /// Enough of the screen to catch the last exchange, small enough to
    /// keep the request quick.
    static let screenLines = 60

    /// Nil when claude is missing, fails, or takes longer than `timeout`.
    static func suggestName(context: String, timeout: Duration = .seconds(30)) async -> String? {
        guard let path = installedPath() else { return nil }
        let output = await run(path, input: context, timeout: timeout)
        return output.flatMap(cleaned)
    }

    /// The first line of the reply, stripped of quotes and stray
    /// punctuation a model sometimes adds anyway.
    static func cleaned(_ reply: String) -> String? {
        let line = reply
            .split(whereSeparator: \.isNewline)
            .first
            .map { $0.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters).union(.symbols)) }
        guard let line, !line.isEmpty, line.count <= 40 else { return nil }
        return line
    }

    private static func run(_ path: String, input: String, timeout: Duration) async -> String? {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = [
                "-p", "Name this window.",
                "--model", "haiku",
                "--system-prompt", instructions,
                "--tools", "",
                "--strict-mcp-config",
                "--no-session-persistence",
                "--settings", #"{"disableAllHooks":true}"#
            ]
            process.currentDirectoryURL = FileManager.default.temporaryDirectory

            // Finder-launched apps get launchd's bare C-locale environment;
            // force UTF-8 so non-ASCII context and replies survive.
            var environment = ProcessInfo.processInfo.environment
            environment["LC_CTYPE"] = "en_US.UTF-8"
            process.environment = environment

            let stdin = Pipe()
            let stdout = Pipe()
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { process in
                let data = stdout.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(
                    returning: process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
                )
            }
            do {
                try process.run()
                stdin.fileHandleForWriting.write(Data(input.utf8))
                try? stdin.fileHandleForWriting.close()
                Task {
                    try? await Task.sleep(for: timeout)
                    if process.isRunning {
                        process.terminate()
                    }
                }
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: nil)
            }
        }
    }
}
