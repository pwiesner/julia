import SwiftUI

struct TmuxWindow: Identifiable, Hashable, Sendable {
    let id: String
    let index: Int
    let name: String
    let sessionName: String
    let isActive: Bool
    /// True only for the window the user's client is actually on. Distinct
    /// from `isActive`, which every session's frontmost window reports —
    /// with several sessions attached that's several windows.
    let isCurrent: Bool
    let lastActivity: Date?
    /// Working directory of the window's active pane.
    let currentPath: String?
    /// Foreground process of the window's active pane (e.g. "zsh", "claude").
    let currentCommand: String?
    /// Checked-out branch of the repository at `currentPath`, if any.
    let gitBranch: String?
    /// The branch's description, when one was written — `git tree` stores
    /// the note a worktree was created with there.
    let gitDescription: String?
    /// Root process of the window's active pane (usually the shell).
    let panePid: Int?
    /// The pane's terminal title. Claude Code keeps a task summary here;
    /// shells usually leave the hostname.
    let paneTitle: String?
    /// What the Claude session in this window's directory is doing, if
    /// known. Mutable because it's filled in by a second, slower pass after
    /// the window list has already been shown.
    var agentActivity: ClaudeActivity?
    /// The agent's notification text (e.g. the permission request), when
    /// its session reports through beeper.
    var agentMessage: String?
    /// Exactly when the agent entered its current state, when known —
    /// truer than pane activity, which any output can freshen.
    var agentSince: Date?
    /// The exact pane the agent's session reported from, when known.
    var agentPaneId: String?
    /// What's actually running in the pane, with arguments ("task admin",
    /// not "zsh"). Filled by the slow pass; nil at a bare prompt.
    var foregroundCommandLine: String?
    /// What the agent is working on — the last human prompt from its
    /// transcript — when its session reports through beeper.
    var agentTask: String?
    /// Tokens occupying the agent's context, when its session reports
    /// through beeper. A raw count: the model's window size isn't
    /// knowable here, so no percentage.
    var agentContextTokens: Int?
    /// When the agent's prompt cache expires, if its status line says.
    var agentCache: PromptCacheState?
    /// Claude Code compacted the conversation by itself since the user's
    /// last prompt.
    var isAgentCompacted = false

    init(
        id: String,
        index: Int,
        name: String,
        sessionName: String,
        isActive: Bool = false,
        isCurrent: Bool = false,
        lastActivity: Date? = nil,
        currentPath: String? = nil,
        currentCommand: String? = nil,
        gitBranch: String? = nil,
        gitDescription: String? = nil,
        panePid: Int? = nil,
        paneTitle: String? = nil,
        agentActivity: ClaudeActivity? = nil
    ) {
        self.id = id
        self.index = index
        self.name = name
        self.sessionName = sessionName
        self.isActive = isActive
        self.isCurrent = isCurrent
        self.lastActivity = lastActivity
        self.currentPath = currentPath
        self.currentCommand = currentCommand
        self.gitBranch = gitBranch
        self.gitDescription = gitDescription
        self.panePid = panePid
        self.paneTitle = paneTitle
        self.agentActivity = agentActivity
    }

    /// Last component of the pane's working directory — the "project" the
    /// window is sitting in. Nil at uninformative locations like "/" or home.
    var projectName: String? {
        guard let currentPath else { return nil }
        // tmux emits paths without a trailing slash, but normalize both
        // sides anyway so the home comparison can't miss.
        let path = Self.trimmingTrailingSlash(currentPath)
        let home = Self.trimmingTrailingSlash(
            FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        )
        guard !path.isEmpty, path != "/", path != home else { return nil }
        return URL(filePath: path).lastPathComponent
    }

    /// Folder that `git tree` keeps a project's worktrees in.
    private static let worktreeContainer = ".worktrees"

    /// The worktree this window sits in, at any depth: the project the
    /// worktree belongs to and the worktree's own name. Recognized by the
    /// `git tree` layout, `<project>/.worktrees/<name>`, so no git call.
    var worktree: (project: String, name: String)? {
        guard let currentPath else { return nil }
        let components = URL(filePath: currentPath).standardizedFileURL.pathComponents
        guard let container = components.lastIndex(of: Self.worktreeContainer),
              container >= 1, container + 1 < components.count
        else { return nil }
        return (components[container - 1], components[container + 1])
    }

    /// "julia/review-kims-pr": how a worktree window is named. Its folder
    /// name alone would be the task, without the project it belongs to.
    var worktreeLabel: String? {
        worktree.map { "\($0.project)/\($0.name)" }
    }

    private static func trimmingTrailingSlash(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Where the window lives when that's not a project: "~" or "/" —
    /// just enough to explain an otherwise naked shell.
    var locationLabel: String? {
        guard projectName == nil, let currentPath else { return nil }
        let path = Self.trimmingTrailingSlash(currentPath)
        let home = Self.trimmingTrailingSlash(
            FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        )
        if path == home { return "~" }
        if path == "/" { return "/" }
        return nil
    }

    /// Foreground commands that indicate a coding agent is running in the pane.
    private static let agentCommands: Set<String> = ["claude", "claude.exe", "codex", "aider", "gemini"]

    static func isAgentCommand(_ command: String?) -> Bool {
        guard let command else { return false }
        return agentCommands.contains(command.lowercased())
    }

    /// Claude Code (2.1+) sets its process title to a bare version string
    /// like "2.1.191", so that's what tmux reports as the pane command.
    static func isVersionNumber(_ command: String?) -> Bool {
        guard let command else { return false }
        return command.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil
    }

    var isAgentRunning: Bool {
        Self.isAgentCommand(currentCommand) || agentActivity != nil
    }

    /// How recently a waiting session must have been active to count as
    /// genuinely waiting on the user; beyond this it's just idle.
    static let waitingFreshnessLimit: TimeInterval = 24 * 60 * 60

    /// When the agent's current ask began: exact when beeper reports it,
    /// otherwise approximated by the pane's last output.
    var askedAt: Date? {
        agentSince ?? lastActivity
    }

    /// Claude asked for input or permission recently enough that an answer
    /// is plausibly wanted. Sessions parked for days are idle, not waiting.
    var isAwaitingUser: Bool {
        guard let agentActivity, agentActivity != .working else { return false }
        guard let askedAt else { return true }
        return Date.now.timeIntervalSince(askedAt) < Self.waitingFreshnessLimit
    }

    var isIdleAgent: Bool {
        guard let agentActivity, agentActivity != .working else { return false }
        return !isAwaitingUser
    }

    /// Untouched for over a day; listings render these dimmed so live work
    /// stands out.
    var isStale: Bool {
        guard let lastActivity else { return false }
        return Date.now.timeIntervalSince(lastActivity) > Self.waitingFreshnessLimit
    }

    /// Threshold for the tidy view: plain windows this old are candidates
    /// for killing. Higher bar than mere dimming.
    static let tidyThreshold: TimeInterval = 3 * 24 * 60 * 60

    var isTidyCandidate: Bool {
        if isAgentRunning {
            return isIdleAgent
        }
        guard let lastActivity else { return false }
        return Date.now.timeIntervalSince(lastActivity) > Self.tidyThreshold
    }

    /// Waiting freshly, but without asking anything specific: the agent
    /// finished a reply and is resting. Calmer than a question — the
    /// result is ready, no decision is blocked on you.
    var isUnreadReply: Bool {
        agentActivity == .waitingForInput && isAwaitingUser && agentAsk == nil
    }

    /// Short label for the agent's state; the glyph shape shows it visually,
    /// this names it for VoiceOver.
    var agentStatusText: String? {
        switch agentActivity {
        case .working: "working"
        case .waitingForInput:
            if isAwaitingUser {
                isUnreadReply ? "finished, unread" : "your turn"
            } else {
                "idle"
            }
        case .waitingForPermission: isAwaitingUser ? "needs permission" : "idle"
        case nil: nil
        }
    }

    /// SF Symbol for agent windows: a lock while blocked on permission, a
    /// filled speech bubble when it asked something, a checked bubble when
    /// it just finished a reply, an outline once it's gone idle, sparkles
    /// otherwise. Nil for non-agent windows.
    var agentGlyph: String? {
        guard isAgentRunning else { return nil }
        return switch agentActivity {
        case .waitingForPermission: isAwaitingUser ? "lock.fill" : "bubble.left"
        case .waitingForInput:
            if isAwaitingUser {
                isUnreadReply ? "checkmark.bubble.fill" : "bubble.left.fill"
            } else {
                "bubble.left"
            }
        default: "sparkles"
        }
    }

    /// The icon's meaning as a role; the theme picks the colour. Nil for
    /// windows without an agent.
    var agentTone: AgentTone? {
        switch agentActivity {
        case .working: .working
        case .waitingForPermission: isAwaitingUser ? .permission : .idle
        case .waitingForInput:
            if isAwaitingUser {
                isUnreadReply ? .unread : .ask
            } else {
                .idle
            }
        case nil: isAgentRunning ? .working : nil
        }
    }

    /// What the user should know before replying, most pressing first:
    /// a deadline, then a cost, then a fact.
    var agentCaution: AgentCaution? {
        if agentCache?.isClose() == true {
            .goingCold
        } else if agentCache?.isCostlyCold() == true {
            .cold
        } else if isAgentCompacted {
            .compacted
        } else {
            nil
        }
    }

    /// True when the name is tmux's automatic rename (the foreground process)
    /// rather than something the user chose.
    var hasAutomaticName: Bool {
        name.isEmpty || name == currentCommand
    }

    /// Name to show in listings. Auto-generated names like "zsh" or
    /// "claude.exe" say nothing about the window, so prefer the project
    /// directory when there is one — or the project/worktree pair, since a
    /// worktree's folder is named after its task, not its project.
    /// User-chosen names win.
    var displayName: String {
        if hasAutomaticName, let worktreeLabel {
            worktreeLabel
        } else if hasAutomaticName, let projectName {
            projectName
        } else {
            name.isEmpty ? (currentCommand ?? "?") : name
        }
    }

    /// `displayName` with ls -F semantics: folder-derived titles carry a
    /// trailing slash, so "julia/" (just the cwd) and "julia" (a name
    /// someone chose) read differently at a glance.
    var displayTitle: String {
        hasAutomaticName && projectName != nil ? displayName + "/" : displayName
    }

    /// Foreground command cleaned for display: a Claude session whose
    /// process title is its version number reads "claude", ".exe"
    /// suffixes drop. The detail line's last resort — identity like the
    /// project lives in the title accessory, not here.
    var commandLabel: String? {
        currentCommand.map { command in
            if Self.isVersionNumber(command), agentActivity != nil {
                "claude"
            } else if command.hasSuffix(".exe") {
                String(command.dropLast(4))
            } else {
                command
            }
        }
    }

    /// Claude Code titles its pane with a live summary of the current
    /// task ("✳ Improve movie title matching"). For agent windows the
    /// transcript can't cover — sessions from before beeper's hooks —
    /// the title is the next best answer to "what is this one doing".
    var titleTask: String? {
        guard isAgentRunning, let paneTitle else { return nil }
        let stripped = String(paneTitle.drop { !$0.isLetter && !$0.isNumber })
            .trimmingCharacters(in: .whitespaces)
        guard !stripped.isEmpty, stripped != "Claude Code" else { return nil }
        return stripped
    }

    /// The agent's message when it actually says something. The generic
    /// "waiting for your input" boilerplate is a state, not an ask —
    /// rendering it urgently is a false alarm.
    var agentAsk: String? {
        guard let agentMessage else { return nil }
        return agentMessage.lowercased() == "claude is waiting for your input" ? nil : agentMessage
    }

    /// True if the window's name, project directory, path, foreground
    /// command, branch, or branch description matches the query. Used for
    /// palette filtering — the description is how a weeks-old worktree is
    /// found again by what it was for.
    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        if name.localizedStandardContains(query) { return true }
        if let currentPath, currentPath.localizedStandardContains(query) { return true }
        if let currentCommand, currentCommand.localizedStandardContains(query) { return true }
        if let gitBranch, gitBranch.localizedStandardContains(query) { return true }
        if let gitDescription, gitDescription.localizedStandardContains(query) { return true }
        return false
    }
}
