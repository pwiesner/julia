import BeeperKit
import Foundation

actor TmuxService {
    /// Field separator for `-F` format strings. Window names and pane paths
    /// can contain ":" (or nearly anything else printable), so fields need an
    /// exotic separator. It must be a *printable* character: tmux escapes
    /// non-printable bytes in format output (U+001F would arrive as the
    /// literal text "\037"), so the ASCII unit separator itself is unusable.
    /// U+241F (␟, "symbol for unit separator") passes through verbatim and
    /// does not plausibly appear in session names, window names, or paths.
    private static let fieldSeparator = "\u{241F}"

    private let tmuxPath: String
    private let transcripts = TranscriptService()

    /// Where tmux is installed, probing common locations.
    nonisolated static func installedPath() -> String? {
        ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
            .first { FileManager.default.fileExists(atPath: $0) }
    }

    init() {
        self.tmuxPath = Self.installedPath() ?? "tmux"
    }

    // MARK: - Query Commands

    func listSessions() async throws -> [TmuxSession] {
        // Two tmux calls regardless of session count: one for sessions,
        // one for ALL windows across ALL sessions. This is O(1) in tmux
        // process spawns and scales cleanly to hundreds of sessions/windows.
        let sep = Self.fieldSeparator
        async let sessionsOutput = execute([
            "list-sessions",
            "-F",
            ["#{session_id}", "#{session_name}", "#{session_attached}", "#{session_last_attached}", "#{session_created}"]
                .joined(separator: sep)
        ])

        // Pane fields resolve to the window's active pane.
        async let windowsOutput = execute([
            "list-windows",
            "-a",
            "-F",
            ["#{session_id}", "#{session_name}", "#{window_id}", "#{window_index}", "#{window_name}",
             "#{window_active}", "#{window_activity}", "#{pane_current_path}", "#{pane_current_command}",
             "#{pane_pid}", "#{pane_title}"]
                .joined(separator: sep)
        ])

        // The window the user's client is on. window_active can't answer
        // this: every attached session has an "active" window. Errors (no
        // client at all) just mean no window is current.
        async let currentWindowOutput = execute(["display-message", "-p", "#{window_id}"])

        let (sessionsLines, windowsLines) = try await (sessionsOutput, windowsOutput)
        let currentWindowId = (try? await currentWindowOutput) ?? ""
        guard !sessionsLines.isEmpty else { return [] }

        // Bucket all windows by session id in one pass. Branch lookups are
        // file reads; cache per refresh since windows often share a directory.
        var windowsBySessionId: [String: [TmuxWindow]] = [:]
        var branchByPath: [String: String?] = [:]
        var descriptionByPath: [String: String?] = [:]
        for line in windowsLines.components(separatedBy: "\n") where !line.isEmpty {
            let parts = line.components(separatedBy: sep)
            guard parts.count >= 9,
                  let index = Int(parts[3]) else { continue }

            let sessionId = parts[0]
            let lastActivity: Date? = {
                guard let timestamp = TimeInterval(parts[6]), timestamp > 0 else { return nil }
                return Date(timeIntervalSince1970: timestamp)
            }()
            let currentPath = parts[7].isEmpty ? nil : parts[7]
            let currentCommand = parts[8].isEmpty ? nil : parts[8]
            let panePid = parts.count > 9 ? Int(parts[9]) : nil
            let paneTitle = parts.count > 10 && !parts[10].isEmpty ? parts[10] : nil
            let gitBranch = currentPath.flatMap { path in
                branchByPath[path, default: GitService.currentBranch(forDirectory: path)]
            }
            if let currentPath { branchByPath[currentPath] = gitBranch }
            let gitDescription: String? = if let currentPath, let gitBranch {
                descriptionByPath[currentPath, default: GitService.branchDescription(forDirectory: currentPath, branch: gitBranch)]
            } else {
                nil
            }
            if let currentPath { descriptionByPath[currentPath] = gitDescription }
            // Agent activity is deliberately NOT resolved here: it needs a
            // pane capture per candidate window, which dominates load time
            // on large servers. See agentActivities(in:).
            let window = TmuxWindow(
                id: parts[2],
                index: index,
                name: parts[4],
                sessionName: parts[1],
                isActive: parts[5] == "1",
                isCurrent: parts[2] == currentWindowId,
                lastActivity: lastActivity,
                currentPath: currentPath,
                currentCommand: currentCommand,
                gitBranch: gitBranch,
                gitDescription: gitDescription,
                panePid: panePid,
                paneTitle: paneTitle
            )
            windowsBySessionId[sessionId, default: []].append(window)
        }

        var sessions: [TmuxSession] = []
        for line in sessionsLines.components(separatedBy: "\n") where !line.isEmpty {
            let parts = line.components(separatedBy: sep)
            guard parts.count >= 5 else { continue }

            let sessionId = parts[0]
            let sessionName = parts[1]
            let isAttached = parts[2] == "1"
            // tmux returns 0 for sessions that have never been attached.
            let lastAttached: Date? = {
                guard let timestamp = TimeInterval(parts[3]), timestamp > 0 else { return nil }
                return Date(timeIntervalSince1970: timestamp)
            }()
            let created: Date? = {
                guard let timestamp = TimeInterval(parts[4]), timestamp > 0 else { return nil }
                return Date(timeIntervalSince1970: timestamp)
            }()

            sessions.append(TmuxSession(
                id: sessionId,
                name: sessionName,
                windows: windowsBySessionId[sessionId] ?? [],
                isAttached: isAttached,
                lastAttached: lastAttached,
                created: created
            ))
        }

        // tmux produced output but nothing parsed: something mangled the
        // field separator. Fail loudly rather than showing an empty palette.
        guard !sessions.isEmpty else {
            throw TmuxError.executionFailed("Could not parse tmux output — unexpected format")
        }

        return sessions
    }

    /// Commands whose panes are worth inspecting for a Claude session.
    /// Claude sometimes runs behind a "node" shim, and newer builds title
    /// their process with a bare version string, so plain agent-command
    /// matching misses both; the pane classifier returns nil for actual
    /// node apps or other version-titled processes, so the extra captures
    /// cost a few spawns and nothing else.
    private static func mayHostAgent(_ command: String?) -> Bool {
        TmuxWindow.isAgentCommand(command)
            || command?.lowercased() == "node"
            || TmuxWindow.isVersionNumber(command)
    }

    /// Maps every pane id to its window id, for resolving beeper sessions
    /// (which record their $TMUX_PANE) to windows.
    private nonisolated func paneWindowMap() async throws -> [String: String] {
        let sep = Self.fieldSeparator
        let output = try await execute([
            "list-panes", "-a", "-F",
            ["#{pane_id}", "#{window_id}"].joined(separator: sep)
        ])
        var map: [String: String] = [:]
        for line in output.components(separatedBy: "\n") where !line.isEmpty {
            let parts = line.components(separatedBy: sep)
            guard parts.count >= 2 else { continue }
            map[parts[0]] = parts[1]
        }
        return map
    }

    /// Whether a beeper session's recorded directory is consistent with the
    /// pane it claims. Claude's cwd can legitimately sit below the pane's
    /// path (it was launched from a subdirectory) or above it (the pane has
    /// since cd'd deeper), so containment in either direction counts as
    /// agreement — only an outright different tree rejects the entry. When
    /// either side is unknown there is nothing to disprove, so the claim
    /// stands and the pane match decides.
    nonisolated static func directoriesAgree(_ sessionPath: String, _ panePath: String?) -> Bool {
        guard let panePath else { return true }
        let session = trimmingTrailingSlash(sessionPath)
        let pane = trimmingTrailingSlash(panePath)
        guard !session.isEmpty, !pane.isEmpty else { return true }
        return session == pane || session.hasPrefix("\(pane)/") || pane.hasPrefix("\(session)/")
    }

    private nonisolated static func trimmingTrailingSlash(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Captures the given window's active pane and classifies any Claude
    /// session found in it.
    private nonisolated func paneActivity(windowId: String) async -> ClaudeActivity? {
        guard let text = try? await execute(["capture-pane", "-p", "-t", windowId]) else { return nil }
        return ClaudeSessionService.activity(fromPaneText: text)
    }

    /// A window's agent classification, with whatever context the source
    /// provides: beeper-backed entries carry the exact ask time and the
    /// notification text; scraped entries have only the activity.
    struct AgentStatus: Sendable, Equatable {
        var activity: ClaudeActivity
        var message: String?
        var since: Date?
        /// The exact pane the session reported from — the address for
        /// sending anything back to the agent.
        var paneId: String?
        /// What the agent is working on: the last human prompt from its
        /// transcript, when its session reports one.
        var task: String?
        /// Tokens occupying the agent's context, from the same transcript.
        var contextTokens: Int?
        /// When the session's prompt cache goes cold, if its status line
        /// reports it.
        var cache: PromptCacheState?
        /// Claude Code compacted the conversation by itself since the
        /// user's last prompt.
        var isCompacted = false
    }

    /// Classifies agent state for every candidate window. Sessions that
    /// report through beeper hooks are authoritative — exact state, mapped
    /// to their window by pane id, no scraping. Windows without beeper
    /// data fall back to pane-capture classification, a bounded number at
    /// a time. Kept separate from listSessions() so the palette paints
    /// immediately; on servers with 100+ windows the captures otherwise
    /// add whole seconds of latency.
    nonisolated func agentActivities(in windows: [TmuxWindow]) async -> [String: AgentStatus] {
        var result: [String: AgentStatus] = [:]

        // A pane id alone is not a safe key into the beeper store, on two
        // counts. The store outlives the tmux server — files are only
        // removed on SessionEnd, which never fires for a kill, a reboot,
        // or a closed terminal — and ids restart at %0 with each server,
        // so weeks-dead sessions land squarely on live windows. And the
        // recorded pane is latched when the session starts and never
        // revised, so resuming in another pane leaves it pointing at the
        // old one. The recorded directory has to agree with the pane's
        // before the entry is believed; where two survivors still claim
        // one window, the freshest report wins.
        if let paneMap = try? await paneWindowMap() {
            let panePaths = Dictionary(
                windows.map { ($0.id, $0.currentPath) },
                uniquingKeysWith: { first, _ in first }
            )
            let sessions = BeeperStore.sessions()
            PromptCacheService.prune(keeping: Set(sessions.map(\.sessionId)))
            let claims = sessions
                .compactMap { session -> (windowId: String, session: AgentSession)? in
                    guard let pane = session.tmuxPane, let windowId = paneMap[pane] else { return nil }
                    guard Self.directoriesAgree(session.cwd, panePaths[windowId] ?? nil) else { return nil }
                    return (windowId, session)
                }
                .sorted { $0.session.updatedAt < $1.session.updatedAt }

            for (windowId, session) in claims {
                let activity: ClaudeActivity = switch session.state {
                case .working: .working
                case .waitingForInput: .waitingForInput
                case .waitingForPermission: .waitingForPermission
                }
                let summary: TranscriptService.Summary? = if let path = session.transcriptPath {
                    await transcripts.summary(transcriptPath: path)
                } else {
                    nil
                }
                result[windowId] = AgentStatus(
                    activity: activity,
                    message: session.message,
                    since: session.since,
                    paneId: session.tmuxPane,
                    task: summary?.task,
                    contextTokens: summary?.contextTokens,
                    cache: PromptCacheService.state(sessionId: session.sessionId),
                    isCompacted: summary?.compactedSincePrompt ?? false
                )
            }
        }

        // Beeper knows an ask happened but not the approval: no hook
        // fires between "permission granted" and the next tool boundary,
        // so a long tool run reads as waiting_for_permission for
        // minutes. The pane knows — Claude Code swaps the prompt for
        // its working spinner — so permission waits are verified
        // against what the pane actually shows.
        let verify = result.filter { $0.value.activity == .waitingForPermission }.map(\.key)
        let candidates = windows
            .filter { result[$0.id] == nil && Self.mayHostAgent($0.currentCommand) }
            .map(\.id)
        guard !(verify.isEmpty && candidates.isEmpty) else { return result }
        await withTaskGroup(of: (String, ClaudeActivity?).self) { group in
            var pending = (verify + candidates).makeIterator()
            func addNext() -> Bool {
                guard let id = pending.next() else { return false }
                group.addTask { (id, await self.paneActivity(windowId: id)) }
                return true
            }
            // Each capture briefly ties up a thread while tmux responds;
            // keep the fan-out modest so the thread pool isn't starved.
            var started = 0
            while started < 6, addNext() { started += 1 }
            for await (id, activity) in group {
                if var existing = result[id] {
                    // A beeper permission-wait the pane contradicts:
                    // the ask was answered, the tool is running.
                    if activity == .working, existing.activity == .waitingForPermission {
                        existing.activity = .working
                        existing.message = nil
                        result[id] = existing
                    }
                } else if let activity {
                    result[id] = AgentStatus(activity: activity)
                }
                _ = addNext()
            }
        }
        return result
    }

    /// What's actually running in each pane, keyed by pane pid: the
    /// newest immediate child of the pane's root process, with its
    /// arguments — "task admin" rather than "zsh". One ps spawn covers
    /// every pane; a shell at a bare prompt has no child and no entry.
    nonisolated func foregroundCommandLines(panePids: Set<Int>) async -> [Int: String] {
        guard !panePids.isEmpty,
              let output = try? await runProcess("/bin/ps", arguments: ["-axo", "ppid=,pid=,command="])
        else { return [:] }

        var newestChild: [Int: (pid: Int, command: String)] = [:]
        for line in output.components(separatedBy: "\n") {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3,
                  let ppid = Int(parts[0]),
                  let pid = Int(parts[1]),
                  panePids.contains(ppid) else { continue }
            if let existing = newestChild[ppid], existing.pid > pid { continue }
            newestChild[ppid] = (pid, String(parts[2]))
        }
        return newestChild.mapValues { String($0.command.prefix(80)) }
    }

    /// Snapshot of an active pane's visible state, including the actual
    /// pane dimensions so a renderer can size itself correctly.
    struct PaneCapture: Sendable {
        let content: String
        let cols: Int
        let rows: Int
    }

    /// Captures the current visible content of the active pane in the given
    /// target window along with its pixel dimensions. Target format is
    /// "<session>:<window_index>". Two parallel tmux calls (capture + size).
    func capturePane(target: String) async throws -> PaneCapture {
        async let content = execute([
            "capture-pane",
            "-p",
            "-e",
            "-J",
            "-t", target
        ])
        async let dimensions = execute([
            "display-message",
            "-p",
            "-t", target,
            "#{pane_width}x#{pane_height}"
        ])

        let (text, dim) = try await (content, dimensions)
        let parts = dim.components(separatedBy: "x")
        guard parts.count == 2,
              let cols = Int(parts[0]),
              let rows = Int(parts[1]) else {
            throw TmuxError.executionFailed("Invalid pane dimensions: \(dim)")
        }
        return PaneCapture(content: text, cols: cols, rows: rows)
    }

    /// The bottom of the active pane in `target` plus some scrollback, as
    /// plain text — no colours, wrapped lines joined.
    func paneText(target: String, scrollback: Int = 60) async throws -> String {
        try await execute(["capture-pane", "-p", "-J", "-t", target, "-S", "-\(scrollback)"])
    }

    /// The server's global hooks, for install checks and the health page.
    func globalHooks() async throws -> String {
        try await execute(["show-hooks", "-g"])
    }

    /// Installs the hooks that report native window switches to julia's
    /// visit log. Idempotent, and appending (-a) so any hooks the user
    /// already has survive. The ids are single-quoted for the hook's
    /// shell — a session id like "$3" must reach the log as text, not
    /// expand as a variable — while $(date) stays outside them so the
    /// timestamp is evaluated when the hook fires.
    func installVisitHooks(logPath: String) async throws {
        let lines = ((try? await globalHooks()) ?? "").components(separatedBy: "\n")
        let report = "run-shell \"echo '#{window_id} #{session_id}' $(date +%s) >> \(logPath)\""
        // client-session-changed covers switching sessions; there is no
        // "after-switch-client" hook. Checked per hook, so a partial
        // install (or a future added hook) completes itself.
        for hook in ["after-select-window", "client-session-changed"] {
            let installed = lines.contains { $0.hasPrefix(hook + "[") && $0.contains("visits.log") }
            guard !installed else { continue }
            _ = try await execute(["set-hook", "-ga", hook, report])
        }
    }

    /// The tmux server's pid. It changes only when the server itself is
    /// replaced — which is precisely when every hook installed on the old
    /// one ceases to exist, since tmux keeps hooks in server memory.
    func serverPid() async -> String? {
        guard let pid = try? await execute(["display-message", "-p", "#{pid}"]) else { return nil }
        let trimmed = pid.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func isServerRunning() async -> Bool {
        do {
            _ = try await execute(["list-sessions"])
            return true
        } catch {
            return false
        }
    }

    // MARK: - Session Commands

    func switchToSession(_ sessionName: String) async throws {
        _ = try await execute(["switch-client", "-t", sessionName])
    }

    func createSession(name: String, workingDirectory: String? = nil) async throws {
        // Always pass -c: without it the session inherits julia's own
        // cwd, which is "/" when the app was launched from Finder.
        let directory = workingDirectory
            ?? FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        _ = try await execute(["new-session", "-d", "-s", name, "-c", directory])
        _ = try await execute(["switch-client", "-t", name])
    }

    func renameSession(from oldName: String, to newName: String) async throws {
        _ = try await execute(["rename-session", "-t", oldName, newName])
    }

    func killSession(_ sessionName: String) async throws {
        _ = try await execute(["kill-session", "-t", sessionName])
    }

    // MARK: - Window Commands

    func switchToWindow(sessionName: String, windowIndex: Int) async throws {
        _ = try await execute(["select-window", "-t", "\(sessionName):\(windowIndex)"])
        _ = try await execute(["switch-client", "-t", sessionName])
    }

    /// The window the user's client is on right now, asked fresh. One
    /// short tmux call, for when a scan's answer may be a moment old.
    nonisolated func currentWindowId() async -> String? {
        let output = try? await execute(["display-message", "-p", "#{window_id}"])
        let id = output?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return id.isEmpty ? nil : id
    }

    /// PID of the attached tmux client, the most recently active one if
    /// several are attached — the process whose ancestry leads to the
    /// terminal app hosting the user's session.
    nonisolated func attachedClientPid() async -> Int? {
        let sep = Self.fieldSeparator
        guard let output = try? await execute([
            "list-clients", "-F",
            ["#{client_activity}", "#{client_pid}"].joined(separator: sep)
        ]) else { return nil }
        return output.components(separatedBy: "\n")
            .compactMap { line -> (activity: TimeInterval, pid: Int)? in
                let parts = line.components(separatedBy: sep)
                guard parts.count >= 2,
                      let activity = TimeInterval(parts[0]),
                      let pid = Int(parts[1]) else { return nil }
                return (activity, pid)
            }
            .max { $0.activity < $1.activity }?
            .pid
    }

    func createWindow(in sessionName: String? = nil) async throws {
        if let session = sessionName {
            _ = try await execute(["new-window", "-t", session])
        } else {
            _ = try await execute(["new-window"])
        }
    }

    func moveWindow(to sessionName: String) async throws {
        _ = try await execute(["move-window", "-t", sessionName])
    }

    /// Types text into a pane and submits it. The return is sent separately
    /// after a beat: Claude Code groups rapid input as a paste, and an
    /// Enter inside that window becomes a literal newline in the input box
    /// instead of a submit.
    func sendKeys(target: String, text: String) async throws {
        _ = try await execute(["send-keys", "-t", target, text])
        try await Task.sleep(for: .milliseconds(300))
        _ = try await execute(["send-keys", "-t", target, "Enter"])
    }

    func killWindow(sessionName: String, windowIndex: Int) async throws {
        _ = try await execute(["kill-window", "-t", "\(sessionName):\(windowIndex)"])
    }

    /// Writes julia's per-window status into `@julia_*` user options, and
    /// the jump summary into the global `@julia_go`, in one tmux run.
    /// Inert by themselves: only status formats that mention them show
    /// anything. A window that closed mid-scan fails its set and cuts the
    /// run short; the next scan repairs it.
    nonisolated func publishStatusLine(_ entries: [StatusLineEntry], go: String) async {
        var arguments = ["set-option", "-g", "@julia_go", go]
        for entry in entries {
            let options = [
                ("@julia_mark", entry.mark),
                ("@julia_name", entry.name),
                ("@julia_next", entry.isNext ? "1" : ""),
                ("@julia_cache", entry.isCacheClose ? "1" : ""),
                ("@julia_cold", entry.isCold ? "1" : ""),
                ("@julia_compacted", entry.isCompacted ? "1" : "")
            ]
            for (option, value) in options {
                arguments += [";", "set-option", "-w", "-t", entry.windowId, option, value]
            }
        }
        _ = try? await execute(arguments)
    }

    func renameWindow(_ newName: String, target: String? = nil) async throws {
        if let target {
            _ = try await execute(["rename-window", "-t", target, newName])
        } else {
            _ = try await execute(["rename-window", newName])
        }
    }

    // MARK: - Execute Command

    func executeCommand(_ command: TmuxCommand) async throws {
        switch command.type {
        case .switchSession:
            guard let session = command.argument else {
                throw TmuxError.missingArgument("session name")
            }
            try await switchToSession(session)

        case .newSession:
            guard let name = command.argument else {
                throw TmuxError.missingArgument("session name")
            }
            try await createSession(name: name, workingDirectory: command.workingDirectory)

        case .renameSession:
            guard let newName = command.argument,
                  let oldName = command.targetSession else {
                throw TmuxError.missingArgument("session names")
            }
            try await renameSession(from: oldName, to: newName)

        case .killSession:
            guard let session = command.argument else {
                throw TmuxError.missingArgument("session name")
            }
            try await killSession(session)

        case .moveWindow:
            guard let session = command.argument else {
                throw TmuxError.missingArgument("target session")
            }
            try await moveWindow(to: session)

        case .newWindow:
            try await createWindow()

        case .renameWindow:
            guard let name = command.argument else {
                throw TmuxError.missingArgument("window name")
            }
            try await renameWindow(name, target: command.targetSession)
        }
    }

    // MARK: - Private

    /// Runs an arbitrary executable and returns stdout. Reads to EOF
    /// before waiting so large output (ps lists every process) can't
    /// deadlock on a full pipe.
    private nonisolated func runProcess(_ path: String, arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = Pipe()
            do {
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: String(data: data, encoding: .utf8) ?? "")
            } catch {
                continuation.resume(throwing: TmuxError.processError(error))
            }
        }
    }

    // Nonisolated so pane captures can run concurrently instead of
    // serializing on the actor. The body only touches locals and the
    // immutable tmuxPath. waitUntilExit blocks the calling thread, which is
    // why callers bound their fan-out.
    private nonisolated func execute(_ arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tmuxPath)
            process.arguments = arguments

            // Finder-launched apps get launchd's bare C-locale environment,
            // under which tmux transliterates the multibyte field separator
            // to "_" and every row fails parsing. Force UTF-8 so output is
            // identical regardless of how the app was launched.
            var environment = ProcessInfo.processInfo.environment
            environment["LC_CTYPE"] = "en_US.UTF-8"
            process.environment = environment

            let pipe = Pipe()
            let errorPipe = Pipe()
            process.standardOutput = pipe
            process.standardError = errorPipe

            do {
                try process.run()
                process.waitUntilExit()

                if process.terminationStatus == 0 {
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    continuation.resume(returning: output)
                } else {
                    let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                    let errorMessage = String(data: errorData, encoding: .utf8) ?? "Unknown error"
                    continuation.resume(throwing: TmuxError.executionFailed(errorMessage))
                }
            } catch {
                continuation.resume(throwing: TmuxError.processError(error))
            }
        }
    }
}

enum TmuxError: LocalizedError {
    case executionFailed(String)
    case processError(Error)
    case missingArgument(String)
    case serverNotRunning

    var errorDescription: String? {
        switch self {
        case .executionFailed(let message):
            "tmux error: \(message)"
        case .processError(let error):
            "Process error: \(error.localizedDescription)"
        case .missingArgument(let arg):
            "Missing argument: \(arg)"
        case .serverNotRunning:
            "tmux server is not running"
        }
    }
}
