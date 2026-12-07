import Foundation

/// Asks Claude Code for tmux window names at three lengths, through the
/// user's own `claude` install and login (`claude -p`). Slow next to the local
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
        You name tmux windows. Reply with exactly three names, one per \
        line, longest first, and nothing else: no quotes, no punctuation, \
        no numbering, no labels, no explanation. All lowercase. \
        Line 1: 2 to 4 words, at most 32 characters. \
        Line 2: 1 or 2 words, at most 16 characters. \
        Line 3: one word, at most 10 characters. \
        Name what the work in the window is about, not the tools it uses.
        """

    /// The three lengths asked for, as (words, characters): a descriptive
    /// name, one that fits the sidebar, and a single word. Haiku often
    /// overshoots, so each line is cut back to its limits here; the
    /// single word gets a little slack over the prompt's 10, since a
    /// word too long is dropped rather than cut.
    private static let tiers: [(maxWords: Int, maxLength: Int)] = [
        (4, 32),
        (2, WindowNameSuggester.sidebarFitLength),
        (1, 12)
    ]

    /// What Claude is told about the window: everything julia knows that
    /// says what the work is, plus the bottom of the screen, which is
    /// usually the most recent exchange. Names already offered are listed
    /// so asking again brings different ones.
    static func context(for window: TmuxWindow, screen: String, avoiding offered: [String] = []) -> String {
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
        let avoid = offered.isEmpty ? [] : ["", "Already suggested, so offer different names: \(offered.joined(separator: ", "))"]
        return (known + avoid + ["", "Bottom of the window's screen:", tail]).joined(separator: "\n")
    }

    /// Enough of the screen to catch the last exchange, small enough to
    /// keep the request quick.
    static let screenLines = 60

    /// Longest first; empty when claude is missing, fails, or takes
    /// longer than `timeout`.
    static func suggestNames(context: String, timeout: Duration = .seconds(30)) async -> [String] {
        guard let path = installedPath() else { return [] }
        let output = await run(path, input: context, timeout: timeout)
        return output.map(cleaned) ?? []
    }

    /// One name per line of the reply, each cut to its tier's limits,
    /// with lines that come out empty or repeat a longer one dropped.
    static func cleaned(_ reply: String) -> [String] {
        let lines = reply
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var names: [String] = []
        for (line, tier) in zip(lines, tiers) {
            if let name = WindowNameSuggester.shortened(String(line), maxWords: tier.maxWords, maxLength: tier.maxLength),
               !names.contains(name) {
                names.append(name)
            }
        }
        return names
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
