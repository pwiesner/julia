import BeeperKit
import Foundation
import SwiftUI

@MainActor
@Observable
final class PaletteViewModel {
    enum Mode: Equatable {
        case browsing
        case selectingTarget(command: TmuxCommandType)
        case enteringInput(command: TmuxCommandType, target: String)
    }

    /// What the empty-query browsing list shows; tab flips between windows
    /// and agents, and the tidy command opens the third.
    enum BrowseList {
        case windows
        /// Agent windows only: waiting on the user first (longest wait at
        /// the top), then working.
        case agents
        /// Cleanup candidates: idle agents to wrap up, stale windows to kill.
        case tidy
        /// The keymap, tig-style.
        case help
    }

    var searchText = ""
    var sessions: [TmuxSession] = []
    var selectedIndex = 0
    var errorMessage: String?
    var isLoading = false
    var mode: Mode = .browsing
    var browseList: BrowseList = .windows
    /// One-shot override for what the next palette open shows, e.g. the
    /// menu bar's keymap item. Consumed by the view on appear, which
    /// otherwise resets to windows.
    var pendingBrowseList: BrowseList?
    /// True while the palette is waiting for a single screen letter,
    /// entered by double-tapping shift — the experiment answer to "the
    /// search field owns every bare key, but ⌘-chords are hard to
    /// remember". The next keypress either picks a screen or falls
    /// through to typing.
    private(set) var isScreenSelectActive = false
    var previewContent: TmuxService.PaneCapture?
    /// The selected window's pull request, once resolved; nil while
    /// unresolved or when there is none.
    var selectedPullRequest: PullRequestService.PullRequest?
    /// Names offered on the rename screen, worked out once when the
    /// window is picked; see WindowNameSuggester.
    private(set) var renameSuggestions: [String] = []
    /// The window on the rename screen, kept for asking Claude about it.
    private var renamingWindow: TmuxWindow?
    /// Claude's names for the window being renamed, longest first, once
    /// it answers.
    private(set) var claudeNameSuggestions: [String] = []
    /// Every name Claude has offered on this rename screen, so asking
    /// again gets a fresh set rather than the same three.
    private var claudeNamesOffered: [String] = []
    private(set) var isAskingClaude = false
    private(set) var didClaudeFail = false
    private var claudeNamingTask: Task<Void, Never>?
    /// Without claude installed, the rename screen offers only local
    /// suggestions.
    private let canAskClaude = ClaudeNamingService.installedPath() != nil

    private let tmuxService = TmuxService()
    private let visitHistory: VisitHistoryService
    private let pullRequests = PullRequestService()
    private var previewTask: Task<Void, Never>?
    private var pullRequestTask: Task<Void, Never>?
    private var screenSelectMonitor: Any?
    private var lastShiftTapAt = Date.distantPast

    /// The history is shared with VisitIngestService — both write to it,
    /// and two instances would silently overwrite each other's saves.
    init(visitHistory: VisitHistoryService = VisitHistoryService()) {
        self.visitHistory = visitHistory
    }
    private var loadGeneration = 0
    private let beeperMonitor = BeeperMonitor()
    private var liveUpdatesTask: Task<Void, Never>?
    /// Whether the palette is on screen; beeper events are ignored while
    /// it isn't, since the next show reloads from scratch anyway.
    private var isPaletteVisible = false

    var placeholder: String {
        switch mode {
        case .browsing:
            switch browseList {
            case .windows: "Search sessions, windows, or commands..."
            case .agents: "Agents — tab for windows"
            case .tidy: "Tidy — ⌘⇧W wrap up · ⌘K kill · esc back"
            case .help: "Keyboard shortcuts — esc back"
            }
        case .selectingTarget(let command):
            switch command {
            case .renameWindow:
                "Select window to rename..."
            default:
                "Select session to \(command.displayName.lowercased())..."
            }
        case .enteringInput(let command, let target):
            switch command {
            case .renameWindow:
                "New name for window \(target):"
            default:
                "New name for \(target):"
            }
        }
    }

    var filteredItems: [PaletteItem] {
        switch mode {
        case .browsing:
            return browsingItems
        case .selectingTarget(let command):
            switch command {
            case .renameWindow:
                return windowPickerItems
            default:
                return sessionPickerItems
            }
        case .enteringInput(let command, let target):
            return command == .renameWindow ? renameItems(target: target) : []
        }
    }

    /// The rename screen: what's typed so far (when anything is), then
    /// Claude, then the local suggestions. With nothing typed the Claude
    /// row is selected on open, so return asks and a second return takes
    /// its answer; a custom name is typed then return.
    private func renameItems(target: String) -> [PaletteItem] {
        let typed = searchText.trimmingCharacters(in: .whitespaces)
        let suggestions = renameSuggestions.filter { $0.caseInsensitiveCompare(typed) != .orderedSame }
        let typedItem = typed.isEmpty ? [] : [renameItem(named: typed, target: target, icon: "pencil")]
        let suggestionItems = suggestions.enumerated().map { offset, name in
            var item = renameItem(named: name, target: target, icon: "lightbulb")
            item.sectionTitle = offset == 0 ? "Suggestions" : nil
            return item
        }
        return typedItem + claudeItems(target: target) + suggestionItems
    }

    /// First on the rename screen after anything typed: the row that asks
    /// Claude, and once it has answered, that row asking again for a
    /// fresh set, with the answers under it.
    private func claudeItems(target: String) -> [PaletteItem] {
        guard canAskClaude else { return [] }
        if !claudeNameSuggestions.isEmpty {
            var again = PaletteItem(
                title: isAskingClaude
                    ? "Asking Claude…"
                    : didClaudeFail ? "Claude didn't answer, try again" : "Ask Claude again",
                subtitle: nil,
                icon: "arrow.clockwise",
                action: .askClaudeForName
            )
            again.sectionTitle = "Claude"
            return [again] + claudeNameSuggestions.map { renameItem(named: $0, target: target, icon: "sparkles") }
        }
        var item = PaletteItem(
            title: isAskingClaude
                ? "Asking Claude…"
                : didClaudeFail ? "Claude didn't answer, try again" : "Ask Claude for a name",
            subtitle: nil,
            icon: "sparkles",
            action: .askClaudeForName
        )
        item.sectionTitle = "Claude"
        return [item]
    }

    private func renameItem(named name: String, target: String, icon: String) -> PaletteItem {
        var item = PaletteItem(
            title: name,
            subtitle: nil,
            icon: icon,
            action: .executeCommand(TmuxCommand(type: .renameWindow, argument: name, targetSession: target))
        )
        item.readsAsName = true
        return item
    }

    private var browsingItems: [PaletteItem] {
        var items: [PaletteItem] = []
        let query = searchText.lowercased().trimmingCharacters(in: .whitespaces)

        // Parse command from search text
        let parsedCommand = parseCommand(from: searchText)

        // "<session>:[<window filter>]" — drill into a session and only
        // show its windows, filtered by what comes after the colon.
        if let (session, windowFilter) = sessionDrillDown(query: query) {
            for window in session.windows {
                if window.matches(windowFilter) {
                    items.append(Self.windowItem(for: window, in: session))
                }
            }
            return items
        }

        // Empty query: the palette's job is jumping, so windows come first
        // in frecency order — the working set assembles at the top and
        // row 0 (preselected) is the previous window, making hotkey+return
        // an instant toggle. Tab flips to the agents overview. Sessions
        // (also by frecency) and commands follow in windows mode.
        if query.isEmpty {
            switch browseList {
            case .agents: return agentOverviewItems
            case .tidy: return tidyItems
            case .help: return []  // the help page renders its own content
            case .windows: break
            }
            // Places first, then everything that can be run. Hiding the
            // commands until typed was tried and needed a line of text
            // to explain itself; a heading and a quieter row do the
            // same job without one.
            items.append(contentsOf: recentWindowItems)
            items.append(contentsOf: frecentSessionItems)
            items.append(contentsOf: Self.allCommandItems)
            return Self.sectioned(items)
        }

        var windowItems: [PaletteItem] = []
        var sessionItems: [PaletteItem] = []
        for session in sessions {
            if session.name.lowercased().contains(query) {
                sessionItems.append(PaletteItem(
                    title: session.name,
                    subtitle: Self.sessionSubtitle(for: session),
                    icon: "terminal",
                    action: .switchSession(session.name)
                ))
            }
            for window in session.windows where window.matches(query) {
                windowItems.append(Self.windowItem(for: window, in: session))
            }
        }

        var commands: [PaletteItem] = []
        if let command = parsedCommand {
            commands.append(PaletteItem(
                title: command.displayText,
                subtitle: "↵ to run",
                icon: command.type.icon,
                action: .executeCommand(command)
            ))
        }
        // Contextual commands appear regardless: a session named "tidy"
        // must not shadow the Tidy up feature (or "help" the keymap).
        addContextualCommands(to: &commands, query: query)

        // What was typed parses as a whole command ("new api", a
        // session's exact name): that is what return should run, so
        // commands lead. Otherwise it is a search, and places lead.
        let places = windowItems + sessionItems
        return Self.sectioned(parsedCommand == nil ? places + commands : commands + places)
    }

    /// Puts a heading over each run of windows, sessions and commands.
    private static func sectioned(_ items: [PaletteItem]) -> [PaletteItem] {
        var previous: PaletteItemKind?
        return items.map { item in
            var item = item
            if item.kind != previous {
                item.sectionTitle = item.kind.title
            }
            previous = item.kind
            return item
        }
    }

    /// All windows in working-set order on one continuous frecency curve,
    /// with the window the user is sitting in last — the palette exists to
    /// leave it. Visited and unvisited windows share the scale rather than
    /// splitting into tiers, so a window last opened a fortnight ago falls
    /// below one that saw output minutes ago instead of pinning the top row.
    private var recentWindowItems: [PaletteItem] {
        let all = sessions.flatMap { session in
            session.windows.map { (session: session, window: $0) }
        }
        let now = Date.now

        func rank(_ window: TmuxWindow) -> Double {
            guard !window.isCurrent else { return -.infinity }
            return visitHistory.score(id: window.id, now: now)
                ?? VisitHistoryService.activityScore(at: window.lastActivity, now: now)
        }

        // Scored once up front: body runs often and rank() walks every
        // recorded visit, which a sort comparator would redo each compare.
        return all
            .map { (entry: $0, rank: rank($0.window)) }
            .sorted { $0.rank > $1.rank }
            .map { Self.windowItem(for: $0.entry.window, in: $0.entry.session) }
    }

    /// All agents in labeled sections: blocked on permission first (they
    /// have a task mid-flight), then waiting for a reply (longest wait
    /// first), working, and idle sessions parked for over a day.
    private var agentOverviewItems: [PaletteItem] {
        let permission = agentWindows
            .filter { $0.window.agentActivity == .waitingForPermission && $0.window.isAwaitingUser }
            .sorted { ($0.window.askedAt ?? .distantPast) < ($1.window.askedAt ?? .distantPast) }
        let waiting = agentWindows
            .filter { $0.window.agentActivity == .waitingForInput && $0.window.isAwaitingUser && !$0.window.isUnreadReply }
            .sorted { ($0.window.askedAt ?? .distantPast) < ($1.window.askedAt ?? .distantPast) }
        let unread = agentWindows
            .filter(\.window.isUnreadReply)
            .sorted { ($0.window.askedAt ?? .distantPast) < ($1.window.askedAt ?? .distantPast) }
        let working = agentWindows
            .filter { $0.window.agentActivity == .working }
            .sorted { ($0.window.lastActivity ?? .distantPast) > ($1.window.lastActivity ?? .distantPast) }
        let idle = agentWindows
            .filter(\.window.isIdleAgent)
            .sorted { ($0.window.lastActivity ?? .distantPast) > ($1.window.lastActivity ?? .distantPast) }

        var items: [PaletteItem] = []
        for group in [(title: "Needs permission", members: permission),
                      (title: "Needs you", members: waiting),
                      (title: "Finished — unread", members: unread),
                      (title: "Working", members: working),
                      (title: "Idle", members: idle)] {
            for (offset, entry) in group.members.enumerated() {
                var item = Self.windowItem(for: entry.window, in: entry.session)
                if offset == 0 {
                    item.sectionTitle = "\(group.title) (\(group.members.count))"
                }
                items.append(item)
            }
        }
        return items
    }

    private var agentWindows: [(session: TmuxSession, window: TmuxWindow)] {
        sessions.flatMap { session in
            session.windows.filter(\.isAgentRunning).map { (session, $0) }
        }
    }

    /// Cleanup candidates: idle agents first (wrap them up before killing),
    /// then windows nothing has touched in days. Oldest first — the most
    /// forgotten window is the most deserving.
    private var tidyItems: [PaletteItem] {
        let all = sessions.flatMap { session in
            session.windows.map { (session: session, window: $0) }
        }
        let idleAgents = all
            .filter { $0.window.isAgentRunning && $0.window.isTidyCandidate }
            .sorted { ($0.window.lastActivity ?? .distantPast) < ($1.window.lastActivity ?? .distantPast) }
        let staleWindows = all
            .filter { !$0.window.isAgentRunning && $0.window.isTidyCandidate }
            .sorted { ($0.window.lastActivity ?? .distantPast) < ($1.window.lastActivity ?? .distantPast) }

        var items: [PaletteItem] = []
        for group in [(title: "Idle agents · ⌘⇧W to wrap up", members: idleAgents),
                      (title: "Stale windows · ⌘K to kill", members: staleWindows)] {
            for (offset, entry) in group.members.enumerated() {
                var item = Self.windowItem(for: entry.window, in: entry.session)
                if offset == 0 {
                    item.sectionTitle = group.title
                }
                items.append(item)
            }
        }
        return items
    }

    /// Header for the actions column. The window list has none of its
    /// own: its rows come under a heading per kind.
    var listHeader: String? {
        guard mode == .browsing else { return "Actions" }
        switch browseList {
        case .windows: return nil
        case .agents: return "Agents"
        case .tidy: return "Tidy up"
        case .help: return "Keyboard shortcuts"
        }
    }

    /// The window behind the currently selected row, if the selection is a
    /// window — drives the preview pane's header.
    var selectedWindow: TmuxWindow? {
        let items = filteredItems
        guard selectedIndex < items.count,
              case .switchWindow(let sessionName, let windowIndex) = items[selectedIndex].action
        else { return nil }
        return sessions.first { $0.name == sessionName }?
            .windows.first { $0.index == windowIndex }
    }

    /// True when agents mode has nothing actionable to show.
    var isAgentListEmpty: Bool {
        mode == .browsing && browseList == .agents
            && searchText.isEmpty && filteredItems.isEmpty
    }

    /// All sessions ranked for flipping, on the same continuous curve the
    /// windows use — last attach standing in for activity — with the
    /// attached session last.
    private var frecentSessionItems: [PaletteItem] {
        let now = Date.now

        func rank(_ session: TmuxSession) -> Double {
            guard !session.isAttached else { return -.infinity }
            return visitHistory.score(id: session.id, now: now)
                ?? VisitHistoryService.activityScore(at: session.lastAttached, now: now)
        }

        return sessions
            .map { (session: $0, rank: rank($0)) }
            .sorted { $0.rank > $1.rank }
            .map { (session, _) in
                PaletteItem(
                    title: session.name,
                    subtitle: Self.sessionSubtitle(for: session),
                    icon: "terminal",
                    action: .switchSession(session.name)
                )
            }
    }

    /// Detects "<session>:<filter>" syntax and returns the matched session
    /// plus the window-filter portion. Returns nil if the query doesn't have
    /// a colon or the part before it doesn't exactly match a session name.
    private func sessionDrillDown(query: String) -> (session: TmuxSession, filter: String)? {
        guard let colonIndex = query.firstIndex(of: ":") else { return nil }
        let sessionPart = String(query[..<colonIndex])
        let filterPart = String(query[query.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
        guard !sessionPart.isEmpty,
              let session = sessions.first(where: { $0.name.lowercased() == sessionPart }) else {
            return nil
        }
        return (session, filterPart)
    }

    private static func sessionSubtitle(for session: TmuxSession) -> String {
        let count = session.windows.count
        let windows = count == 1 ? "1 window" : "\(count) windows"
        return session.isAttached ? "\(windows) (attached)" : windows
    }

    private static func windowItem(for window: TmuxWindow, in session: TmuxSession) -> PaletteItem {
        // Urgency-swap layout: the glyph carries agent state, the title
        // carries identity (name, then branch dimmed), and the one detail
        // line shows whichever matters more right now — the agent's ask
        // when it's blocked on something specific, else its task (with
        // several agents in one directory, the task is what tells their
        // otherwise-identical rows apart), else the window's process.
        // Metrics live in a trailing column where they scan like a table.
        let recency: String? = {
            guard let askedAt = window.askedAt else { return nil }
            let relative = askedAt.formatted(.relative(presentation: .numeric, unitsStyle: .narrow))
            return switch window.agentActivity {
            case .working: "active now"
            case .waitingForInput: window.isUnreadReply ? "finished \(relative)" : "asked \(relative)"
            case .waitingForPermission: "blocked \(relative)"
            case nil: relative
            }
        }()
        // A cold cache says what replying will re-cache, at any size:
        // that number is the cost, and it replaces the context size it
        // all but repeats.
        let context: String? = if let cache = window.agentCache, cache.isCold(), let tokens = cache.recacheTokens {
            "cold \(tokens.formatted(.number.notation(.compactName)))"
        } else {
            window.agentContextTokens.map {
                "\($0.formatted(.number.notation(.compactName))) ctx"
            }
        }
        // Detail ladder, most informative first: the agent's real ask,
        // Claude's own live summary of the work (italic, its words), the
        // last transcript prompt (quoted, the user's words — a fallback
        // because an aside question can masquerade as the task), the
        // pane's running command with arguments, the bare process name.
        let detail: PaletteItem.Detail? = if let ask = window.agentAsk {
            PaletteItem.Detail(kind: .ask, text: ask)
        } else if let summary = window.titleTask {
            PaletteItem.Detail(kind: .task, text: summary)
        } else if let task = window.agentTask {
            PaletteItem.Detail(kind: .task, text: "“\(task)”")
        } else if let commandLine = window.foregroundCommandLine {
            PaletteItem.Detail(kind: .plain, text: commandLine)
        } else if let label = window.commandLabel, label != window.displayName {
            // Skip when it just repeats the title ("zsh" under "zsh").
            PaletteItem.Detail(kind: .plain, text: label)
        } else {
            nil
        }
        // The folder is identity, one of the primary things the eye
        // hunts, so it rides the title — never sacrificed to context.
        // Auto-named windows already promote it to the title itself;
        // homeless windows at ~ or / say so instead of saying nothing.
        // A worktree's title is already project/task, so its accessory
        // carries the note it was created with, and the branch only when
        // it isn't the worktree's own (that would just repeat the title).
        let accessory: String = if let worktree = window.worktree {
            [
                window.displayName == window.worktreeLabel ? nil : window.worktreeLabel,
                window.gitDescription,
                window.gitBranch.flatMap { $0 == worktree.name ? nil : "⎇ \($0)" }
            ].compactMap(\.self).joined(separator: " · ")
        } else {
            [
                (window.displayName == window.projectName ? nil : window.projectName) ?? window.locationLabel,
                window.gitBranch.map { "⎇ \($0)" }
            ].compactMap(\.self).joined(separator: " · ")
        }
        return PaletteItem(
            title: "\(session.name):\(window.index) \(window.displayTitle)",
            subtitle: nil,
            icon: window.agentGlyph ?? "macwindow",
            tone: window.agentTone,
            caution: window.agentCaution,
            isStale: window.isStale,
            titleAccessory: accessory.isEmpty ? nil : accessory,
            detail: detail,
            trailingPrimary: recency,
            trailingSecondary: context,
            action: .switchWindow(sessionName: session.name, windowIndex: window.index)
        )
    }

    private var sessionPickerItems: [PaletteItem] {
        let query = searchText.lowercased().trimmingCharacters(in: .whitespaces)
        return sessions
            .filter { query.isEmpty || $0.name.lowercased().contains(query) }
            .map { session in
                PaletteItem(
                    title: session.name,
                    subtitle: Self.sessionSubtitle(for: session),
                    icon: "terminal",
                    action: .switchSession(session.name)
                )
            }
    }

    private var windowPickerItems: [PaletteItem] {
        let query = searchText.lowercased().trimmingCharacters(in: .whitespaces)
        var items: [PaletteItem] = []
        for session in sessions {
            for window in session.windows {
                let title = "\(session.name):\(window.index) \(window.displayName)"
                if query.isEmpty || title.localizedStandardContains(query) || window.matches(query) {
                    items.append(Self.windowItem(for: window, in: session))
                }
            }
        }
        return items
    }

    func takePendingBrowseList() -> BrowseList? {
        defer { pendingBrowseList = nil }
        return pendingBrowseList
    }

    func refresh() {
        isPaletteVisible = true
        startLiveUpdates()
        startScreenSelectMonitor()
        Task {
            await loadSessions()
        }
    }

    /// Called whenever the palette hides; live reloads pause until the
    /// next show.
    func paletteDidHide() {
        isPaletteVisible = false
        isScreenSelectActive = false
    }

    /// Switches the browsing list to the given screen from anywhere.
    func showScreen(_ list: BrowseList) {
        guard mode == .browsing else { return }
        browseList = list
        searchText = ""
        selectedIndex = 0
        updatePreview()
    }

    // MARK: - Screen select (double-tap shift)

    /// Two shift taps within this window, with no key between, arm
    /// screen select. Tight enough that shift-while-typing can't
    /// masquerade as a double tap.
    private static let shiftDoubleTapWindow: TimeInterval = 0.6

    /// Watches for the double shift tap and, once armed, claims the next
    /// keypress. One long-lived monitor, inert while the palette is
    /// hidden — same lifecycle story as the beeper listener.
    private func startScreenSelectMonitor() {
        guard screenSelectMonitor == nil else { return }
        screenSelectMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            // Not `self?.filter() ?? event`: optional chaining flattens
            // "self is gone" and "filter swallowed the event" into the
            // same nil, and the coalescing would resurrect every event
            // the filter deliberately returned nil for.
            guard let self else { return event }
            return self.filterScreenSelect(event)
        }
    }

    private func filterScreenSelect(_ event: NSEvent) -> NSEvent? {
        guard isPaletteVisible else { return event }

        if event.type == .flagsChanged {
            // Count only bare shift presses: the key itself going down,
            // with no other modifier held (⌘⇧W must not arm this).
            let isShiftKey = event.keyCode == 56 || event.keyCode == 60
            let shiftWentDown = isShiftKey && event.modifierFlags.contains(.shift)
            let bare = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
            guard shiftWentDown, bare else { return event }
            if Date.now.timeIntervalSince(lastShiftTapAt) < Self.shiftDoubleTapWindow {
                lastShiftTapAt = .distantPast
                isScreenSelectActive = true
            } else {
                lastShiftTapAt = .now
            }
            return event
        }

        guard isScreenSelectActive else {
            // A real keystroke between taps means the shift was typing,
            // not signaling.
            lastShiftTapAt = .distantPast
            return event
        }

        isScreenSelectActive = false
        // Lowercased: "shift shift t" naturally ends with shift still
        // held, and a capital T must mean tidy, not "type a T".
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "w": showScreen(.windows); return nil
        case "a": showScreen(.agents); return nil
        case "t": showScreen(.tidy); return nil
        case "/": showScreen(.help); return nil
        default: break
        }
        // esc just cancels; anything else cancels and types normally.
        return event.keyCode == 53 ? nil : event
    }

    /// Reloads the open palette whenever a beeper hook reports a state
    /// change, so the HUD shows working → waiting flips as they happen
    /// instead of freezing at open time. One long-lived listener for the
    /// view model's lifetime: the change stream is single-consumer and
    /// finishes if its iterating task is cancelled, so it is never torn
    /// down between shows — hiding just makes events no-ops.
    private func startLiveUpdates() {
        guard liveUpdatesTask == nil else { return }
        try? beeperMonitor.start()
        liveUpdatesTask = Task { [weak self] in
            guard let changes = self?.beeperMonitor.changes else { return }
            for await _ in changes {
                // Hooks fire in quick bursts (Stop right after
                // PostToolUse); let them settle before reloading.
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.isPaletteVisible else { continue }
                await self.loadSessions(quiet: true)
            }
        }
    }

    /// Loads tmux state into the palette. Quiet loads are the live
    /// refreshes of an already-painted palette: no loading indicator, and
    /// the cursor follows the row it was on — rows re-order as agents
    /// change state, and the selection tracking a *position* would hand
    /// the user's next keystroke to whatever slid underneath it.
    func loadSessions(quiet: Bool = false) async {
        if !quiet { isLoading = true }
        defer { if !quiet { isLoading = false } }
        loadGeneration += 1
        let generation = loadGeneration
        let anchor = quiet ? selectionAnchor() : nil

        do {
            // Fast pass: sessions, windows, branches — two tmux spawns.
            // The palette paints (and MRU-sorts) from this immediately.
            let base = try await tmuxService.listSessions()
            guard generation == loadGeneration else { return }
            // Quiet reloads animate: rows sliding to their new place
            // narrate what changed; teleporting rows just look haunted.
            if quiet {
                // Publishing the bare fast pass would blank every agent
                // field until the slow pass lands, and screens whose
                // membership needs agent state (agents, tidy) would
                // flash their empty view on every live reload.
                let carried = Self.carryingAgentState(from: sessions, onto: base)
                withAnimation(.snappy(duration: 0.25)) { sessions = carried }
            } else {
                sessions = base
                // A fresh open lands here with the selection already on
                // row 0 — no selection *change* ever fires, so the
                // preview must be kicked explicitly or it sits empty
                // until the user moves.
                updatePreview()
            }
            errorMessage = nil
            visitHistory.prune(keeping: Set(base.flatMap(\.windows).map(\.id) + base.map(\.id)))
            if quiet { restoreSelection(toAnchor: anchor) }

            // Slow pass: agent states (beeper first, pane captures as
            // fallback) and what's running in each pane, off the critical
            // path; glyphs and details appear when classification lands.
            let windows = base.flatMap(\.windows)
            async let statusesTask = tmuxService.agentActivities(in: windows)
            async let commandsTask = tmuxService.foregroundCommandLines(
                panePids: Set(windows.compactMap(\.panePid))
            )
            let (statuses, commandLines) = await (statusesTask, commandsTask)
            guard generation == loadGeneration else { return }
            let enriched = base.map { session in
                var session = session
                session.windows = session.windows.map { window in
                    var window = window
                    let status = statuses[window.id]
                    window.agentActivity = status?.activity
                    window.agentMessage = status?.message
                    window.agentSince = status?.since
                    window.agentPaneId = status?.paneId
                    window.agentTask = status?.task
                    window.agentContextTokens = status?.contextTokens
                    window.agentCache = status?.cache
                    window.isAgentCompacted = status?.isCompacted ?? false
                    window.foregroundCommandLine = window.panePid.flatMap { commandLines[$0] }
                    return window
                }
                return session
            }
            if quiet {
                withAnimation(.snappy(duration: 0.25)) { sessions = enriched }
            } else {
                sessions = enriched
            }
            if quiet { restoreSelection(toAnchor: anchor) }
        } catch {
            guard generation == loadGeneration else { return }
            errorMessage = error.localizedDescription
            sessions = []
        }
    }

    /// Grafts the previous listing's agent classification onto freshly
    /// listed sessions, matched by window id. The fast pass knows nothing
    /// about agents, so carried state bridges the gap until the slow
    /// pass replaces it with a fresh classification.
    private static func carryingAgentState(
        from previous: [TmuxSession],
        onto fresh: [TmuxSession]
    ) -> [TmuxSession] {
        let previousWindows = Dictionary(
            previous.flatMap(\.windows).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return fresh.map { session in
            var session = session
            session.windows = session.windows.map { window in
                guard let old = previousWindows[window.id] else { return window }
                var window = window
                window.agentActivity = old.agentActivity
                window.agentMessage = old.agentMessage
                window.agentSince = old.agentSince
                window.agentPaneId = old.agentPaneId
                window.agentTask = old.agentTask
                window.agentContextTokens = old.agentContextTokens
                window.agentCache = old.agentCache
                window.isAgentCompacted = old.isAgentCompacted
                window.foregroundCommandLine = old.foregroundCommandLine
                return window
            }
            return session
        }
    }

    /// Identity of the currently selected row, if it names a session or
    /// window — command rows don't move between reloads and need none.
    private func selectionAnchor() -> String? {
        let items = filteredItems
        guard selectedIndex < items.count else { return nil }
        return Self.anchorKey(for: items[selectedIndex].action)
    }

    /// Puts the cursor back on the anchored row after a live reload, or
    /// clamps it if that row is gone (its agent answered, its window died).
    private func restoreSelection(toAnchor anchor: String?) {
        let items = filteredItems
        let restored = anchor.flatMap { key in
            items.firstIndex { Self.anchorKey(for: $0.action) == key }
        }
        let newIndex = restored ?? min(selectedIndex, max(0, items.count - 1))
        if newIndex != selectedIndex {
            selectedIndex = newIndex  // the view's onChange re-previews
        } else if restored == nil {
            // Same index but possibly a different row now; the preview
            // must not keep playing the old window.
            updatePreview()
        }
    }

    private static func anchorKey(for action: PaletteItem.PaletteAction) -> String? {
        switch action {
        case .switchSession(let name): "session:\(name)"
        case .switchWindow(let sessionName, let windowIndex): "window:\(sessionName):\(windowIndex)"
        default: nil
        }
    }

    /// Resolves stable tmux ids and records the jump against both the
    /// window and its session — window activity is session activity. Ids
    /// survive renames and moves, which "session:index" keys would not.
    private func recordWindowVisit(session: String, windowIndex: Int) {
        guard let session = sessions.first(where: { $0.name == session }) else { return }
        visitHistory.recordVisit(id: session.id)
        if let windowId = session.windows.first(where: { $0.index == windowIndex })?.id {
            visitHistory.recordVisit(id: windowId)
        }
    }

    private func recordSessionVisit(named name: String) {
        guard let id = sessions.first(where: { $0.name == name })?.id else { return }
        visitHistory.recordVisit(id: id)
    }

    /// Streams the selected window's pane into `previewContent`: captures
    /// after a tiny debounce (so rapid arrow-key navigation doesn't spam
    /// tmux), then keeps re-capturing every second while the selection
    /// holds — a working agent's output plays live in the preview. Cancels
    /// any loop from a previous selection.
    func updatePreview() {
        previewTask?.cancel()
        resolveSelectedPullRequest()

        let items = filteredItems
        guard selectedIndex < items.count,
              case .switchWindow(let sessionName, let windowIndex) = items[selectedIndex].action else {
            previewContent = nil
            return
        }

        let target = "\(sessionName):\(windowIndex)"
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    let content = try await self.tmuxService.capturePane(target: target)
                    guard !Task.isCancelled else { return }
                    // Only publish real changes so a quiet pane doesn't
                    // re-render every tick.
                    if content.content != self.previewContent?.content
                        || content.cols != self.previewContent?.cols
                        || content.rows != self.previewContent?.rows {
                        self.previewContent = content
                    }
                } catch {
                    self.previewContent = nil
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Stops the live preview loop; called whenever the palette hides.
    func stopPreview() {
        previewTask?.cancel()
        previewTask = nil
        pullRequestTask?.cancel()
        pullRequestTask = nil
    }

    /// Looks up the selected window's pull request — lazily, off the
    /// selection change, so no gh call ever runs for rows nobody is
    /// looking at. The service caches per repo-and-branch, making
    /// repeat visits free.
    private func resolveSelectedPullRequest() {
        pullRequestTask?.cancel()
        selectedPullRequest = nil
        guard let window = selectedWindow,
              let directory = window.currentPath,
              let branch = window.gitBranch else { return }
        pullRequestTask = Task { [weak self] in
            guard let self else { return }
            let pullRequest = await self.pullRequests.pullRequest(directory: directory, branch: branch)
            guard !Task.isCancelled, self.selectedWindow?.id == window.id else { return }
            self.selectedPullRequest = pullRequest
        }
    }

    /// Opens the selected window's pull request in the browser. Returns
    /// whether there was one to open, so the caller can dismiss.
    func openSelectedPullRequest() -> Bool {
        guard let pullRequest = selectedPullRequest else { return false }
        NSWorkspace.shared.open(pullRequest.url)
        return true
    }

    /// Flips the empty-query list between windows and the agents overview.
    func toggleBrowseList() {
        guard mode == .browsing, searchText.isEmpty else { return }
        browseList = browseList == .windows ? .agents : .windows
        selectedIndex = 0
        updatePreview()
    }

    /// Plain language rather than "/wrap-up": slash commands are snapshotted
    /// at session start, so sessions older than the command file — exactly
    /// the ones tidy targets — wouldn't recognize it. Text works in every
    /// session, and pointing at the file keeps the meaning versioned there,
    /// project override included, resolved by the agent itself.
    private static let wrapUpInstruction = "Wrap up this session gracefully. Follow the instructions in .claude/commands/wrap-up.md if this project has one, otherwise ~/.claude/commands/wrap-up.md."

    /// Sends the wrap-up instruction to the selected agent's pane. Queues
    /// politely if the agent is mid-turn.
    func wrapUpSelectedAgent() {
        guard let window = selectedWindow, window.isAgentRunning else { return }
        let target = window.agentPaneId ?? "\(window.sessionName):\(window.index)"
        Task {
            do {
                try await tmuxService.sendKeys(target: target, text: Self.wrapUpInstruction)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Kills the selected window. Only honored in the tidy view, where
    /// destruction is the stated purpose.
    func killSelectedWindow() {
        guard browseList == .tidy, let window = selectedWindow else { return }
        Task {
            do {
                try await tmuxService.killWindow(sessionName: window.sessionName, windowIndex: window.index)
                await loadSessions()
                selectedIndex = min(selectedIndex, max(0, filteredItems.count - 1))
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Typing on the keymap page returns to the windows list — the page
    /// hides the search bar, so keystrokes must never land invisibly.
    func exitHelpOnTyping() {
        if browseList == .help, !searchText.isEmpty {
            browseList = .windows
            selectedIndex = 0
        }
    }

    /// Cmd+R: straight to the rename screen for the window you're in,
    /// skipping the command and the window picker. The current window
    /// ranks last in the list, so it is never the selected row on open;
    /// "the one I'm looking at" is what a rename usually means.
    func renameCurrentWindow() {
        guard let window = sessions.flatMap(\.windows).first(where: \.isCurrent) else { return }
        beginRenaming(window)
    }

    private func beginRenaming(_ window: TmuxWindow) {
        resetToBrowsing()
        renameSuggestions = WindowNameSuggester.suggestions(for: window)
        renamingWindow = window
        mode = .enteringInput(command: .renameWindow, target: "\(window.sessionName):\(window.index)")
    }

    /// On the rename screen, typing puts the typed name in the top row;
    /// keep the selection there so return applies what was just typed,
    /// not a suggestion the arrow keys left selected earlier.
    func selectTypedNameOnTyping() {
        if case .enteringInput(.renameWindow, _) = mode {
            selectedIndex = 0
        }
    }

    /// Leaves the tidy or help view; returns false if we weren't in one.
    func exitOverlayList() -> Bool {
        guard browseList == .tidy || browseList == .help else { return false }
        browseList = .windows
        selectedIndex = 0
        updatePreview()
        return true
    }

    /// Opens the keymap page.
    func showHelp() {
        showScreen(.help)
    }

    func selectNext() {
        let items = filteredItems
        guard !items.isEmpty else { return }
        selectedIndex = min(selectedIndex + 1, items.count - 1)
    }

    func selectPrevious() {
        selectedIndex = max(selectedIndex - 1, 0)
    }

    /// A new-session command that starts where the user is working —
    /// the current window's directory — rather than wherever julia's
    /// process happens to live.
    private func newSessionCommand(named name: String) -> TmuxCommand {
        TmuxCommand(
            type: .newSession,
            argument: name,
            workingDirectory: sessions.flatMap(\.windows).first(where: \.isCurrent)?.currentPath
        )
    }

    /// The shift-return path: creates a session named after the query,
    /// or switches to it if it already exists.
    func createSessionFromQuery() async -> Bool {
        guard mode == .browsing else { return false }
        let name = searchText.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return false }
        if sessions.contains(where: { $0.name.lowercased() == name.lowercased() }) {
            do {
                try await tmuxService.switchToSession(name)
                recordSessionVisit(named: name)
                return true
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }
        await execute(action: .executeCommand(newSessionCommand(named: name)))
        return errorMessage == nil
    }

    /// Returns `true` if the palette should dismiss after this action, `false` to stay open.
    /// Rows gated behind shift-return only activate from an explicit
    /// click (`fromClick`), never a stray return.
    func executeSelected(fromClick: Bool = false) async -> Bool {
        switch mode {
        case .browsing:
            let items = filteredItems
            guard selectedIndex < items.count else { return false }
            let item = items[selectedIndex]
            if item.requiresShiftEnter, !fromClick { return false }

            // Clicking a chained-flow command transitions into the flow
            // instead of dismissing the palette.
            if case .command(let type) = item.action, beginChainedFlow(for: type) {
                return false
            }

            if case .showWindows = item.action {
                showScreen(.windows)
                return false
            }

            if case .showAgents = item.action {
                showScreen(.agents)
                return false
            }

            if case .showTidy = item.action {
                showScreen(.tidy)
                return false
            }

            if case .showHelp = item.action {
                showScreen(.help)
                return false
            }

            await execute(action: item.action)
            return true

        case .selectingTarget(let command):
            let items = filteredItems
            guard selectedIndex < items.count else { return false }
            let target: String
            switch items[selectedIndex].action {
            case .switchSession(let name):
                target = name
            case .switchWindow(let sessionName, let windowIndex):
                target = "\(sessionName):\(windowIndex)"
            default:
                return false
            }
            if command == .renameWindow, case .switchWindow(let sessionName, let windowIndex) = items[selectedIndex].action,
               let window = sessions.first(where: { $0.name == sessionName })?.windows.first(where: { $0.index == windowIndex }) {
                beginRenaming(window)
                return false
            }
            mode = .enteringInput(command: command, target: target)
            searchText = ""
            selectedIndex = 0
            return false

        case .enteringInput(.renameWindow, let target):
            let items = filteredItems
            guard selectedIndex < items.count else { return false }
            if case .askClaudeForName = items[selectedIndex].action {
                askClaudeForName(target: target)
                return false
            }
            await execute(action: items[selectedIndex].action)
            resetToBrowsing()
            return true

        case .enteringInput(let command, let target):
            let newValue = searchText.trimmingCharacters(in: .whitespaces)
            guard !newValue.isEmpty else { return false }
            let cmd = TmuxCommand(type: command, argument: newValue, targetSession: target)
            await execute(action: .executeCommand(cmd))
            resetToBrowsing()
            return true
        }
    }

    /// Cancels any in-progress chained flow. Returns `true` if a flow was cancelled,
    /// `false` if there was nothing to cancel (caller should treat as a dismiss request).
    func cancelChainedFlow() -> Bool {
        switch mode {
        case .browsing:
            return false
        case .selectingTarget, .enteringInput:
            resetToBrowsing()
            return true
        }
    }

    private func beginChainedFlow(for type: TmuxCommandType) -> Bool {
        switch type {
        case .renameSession, .renameWindow:
            mode = .selectingTarget(command: type)
            searchText = ""
            selectedIndex = 0
            return true
        default:
            return false
        }
    }

    private func resetToBrowsing() {
        mode = .browsing
        searchText = ""
        selectedIndex = 0
        renameSuggestions = []
        renamingWindow = nil
        claudeNamingTask?.cancel()
        claudeNamingTask = nil
        claudeNameSuggestions = []
        claudeNamesOffered = []
        isAskingClaude = false
        didClaudeFail = false
    }

    /// Asks Claude for names in the background; the palette stays
    /// usable, and the answers replace the ask row (or the previous
    /// answers, when asking again — those are passed along so Claude
    /// offers different ones). If the ask row was still selected, the
    /// selection lands on the longest answer that fits the sidebar, so
    /// return applies a name that shows whole there; a row picked while
    /// waiting stays picked. An answer that arrives after the rename
    /// screen closed is dropped.
    private func askClaudeForName(target: String) {
        guard let window = renamingWindow, !isAskingClaude else { return }
        isAskingClaude = true
        didClaudeFail = false
        let avoiding = claudeNamesOffered
        claudeNamingTask = Task {
            let screen = (try? await tmuxService.paneText(target: target)) ?? ""
            let names = await ClaudeNamingService.suggestNames(
                context: ClaudeNamingService.context(for: window, screen: screen, avoiding: avoiding)
            )
            guard !Task.isCancelled, mode == .enteringInput(command: .renameWindow, target: target) else { return }
            let before = filteredItems
            let selected = selectedIndex < before.count ? before[selectedIndex] : nil
            isAskingClaude = false
            didClaudeFail = names.isEmpty
            guard !names.isEmpty else { return }
            claudeNameSuggestions = names
            claudeNamesOffered += names
            let after = filteredItems
            let wasOnAskRow = if case .askClaudeForName = selected?.action { true } else { false }
            if let selected, !wasOnAskRow,
               let kept = after.firstIndex(where: { $0.id == selected.id }) {
                selectedIndex = kept
            } else if let askRow = after.firstIndex(where: { if case .askClaudeForName = $0.action { true } else { false } }) {
                let pick = names.firstIndex { $0.count <= WindowNameSuggester.sidebarFitLength } ?? 0
                selectedIndex = askRow + 1 + pick
            }
        }
    }

    func switchToSession(_ sessionName: String) async {
        do {
            try await tmuxService.switchToSession(sessionName)
            recordSessionVisit(named: sessionName)
            await raiseTerminal()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func switchToWindow(session: String, windowIndex: Int) async {
        do {
            try await tmuxService.switchToWindow(sessionName: session, windowIndex: windowIndex)
            recordWindowVisit(session: session, windowIndex: windowIndex)
            await raiseTerminal()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// A switch the user can't see isn't a switch: invoked from another
    /// app, the tmux jump lands behind it unless the terminal comes
    /// forward too.
    private func raiseTerminal() async {
        TerminalFocusService.activateTerminal(hostingClientPid: await tmuxService.attachedClientPid())
    }

    // MARK: - Private

    private func execute(action: PaletteItem.PaletteAction) async {
        do {
            switch action {
            case .switchSession(let name):
                try await tmuxService.switchToSession(name)
                recordSessionVisit(named: name)
                await raiseTerminal()

            case .switchWindow(let session, let windowIndex):
                try await tmuxService.switchToWindow(sessionName: session, windowIndex: windowIndex)
                recordWindowVisit(session: session, windowIndex: windowIndex)
                await raiseTerminal()

            case .command, .showWindows, .showAgents, .showTidy, .showHelp, .askClaudeForName:
                // Handled before execution or needing more input.
                break

            case .executeCommand(let command):
                try await tmuxService.executeCommand(command)
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func parseCommand(from input: String) -> TmuxCommand? {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: " ", maxSplits: 1).map(String.init)

        guard let firstPart = parts.first?.lowercased() else { return nil }

        // Direct session switch: just type session name
        if let session = sessions.first(where: { $0.name.lowercased() == trimmed.lowercased() }) {
            return TmuxCommand(type: .switchSession, argument: session.name)
        }

        // Command parsing
        switch firstPart {
        case "new", "n":
            if parts.count > 1 {
                return newSessionCommand(named: parts[1])
            }

        case "kill", "k":
            if parts.count > 1 {
                return TmuxCommand(type: .killSession, argument: parts[1])
            }

        case "rename", "r":
            // Format: "rename old to new" or "rename new" (for current session)
            if parts.count > 1 {
                let args = parts[1]
                if args.lowercased().contains(" to ") {
                    let renameParts = args.components(separatedBy: " to ")
                    if renameParts.count == 2 {
                        return TmuxCommand(
                            type: .renameSession,
                            argument: renameParts[1].trimmingCharacters(in: .whitespaces),
                            targetSession: renameParts[0].trimmingCharacters(in: .whitespaces)
                        )
                    }
                }
            }

        case "move", "m":
            if parts.count > 1 {
                let target = parts[1].replacingOccurrences(of: "to ", with: "").trimmingCharacters(in: .whitespaces)
                return TmuxCommand(type: .moveWindow, argument: target)
            }

        case "window", "w":
            return TmuxCommand(type: .newWindow)

        case "rename-window", "rw":
            if parts.count > 1 {
                return TmuxCommand(type: .renameWindow, argument: parts[1])
            }

        case "switch", "s":
            if parts.count > 1 {
                return TmuxCommand(type: .switchSession, argument: parts[1])
            }

        default:
            break
        }

        return nil
    }

    private func addContextualCommands(to items: inout [PaletteItem], query: String) {
        let lowerQuery = query.lowercased()

        if "windows".localizedStandardContains(lowerQuery) {
            items.append(Self.windowsCommandItem)
        }
        if "agents".localizedStandardContains(lowerQuery) {
            items.append(Self.agentsCommandItem)
        }
        if "tidy up".localizedStandardContains(lowerQuery) {
            items.append(Self.tidyCommandItem)
        }
        if "help keys keyboard shortcuts keymap".localizedStandardContains(lowerQuery) {
            items.append(Self.helpCommandItem)
        }

        // If query might be a new session name. Shift-return only:
        // plain return on this row created a graveyard of sessions
        // named after mistyped window numbers.
        if !sessions.contains(where: { $0.name.lowercased() == lowerQuery }) {
            items.append(PaletteItem(
                title: "Create session: \(query)",
                subtitle: "⇧↵ to create",
                icon: TmuxCommandType.newSession.icon,
                requiresShiftEnter: true,
                action: .executeCommand(newSessionCommand(named: query))
            ))
        }

        // Add filtered commands
        for commandType in TmuxCommandType.allCases {
            if commandType.displayName.lowercased().contains(lowerQuery) ||
               commandType.rawValue.contains(lowerQuery) {
                items.append(PaletteItem(
                    title: commandType.displayName,
                    subtitle: commandType.rawValue,
                    icon: commandType.icon,
                    action: .command(commandType)
                ))
            }
        }
    }

    private static let windowsCommandItem = PaletteItem(
        title: "Windows",
        subtitle: "windows",
        icon: "macwindow",
        action: .showWindows
    )

    private static let agentsCommandItem = PaletteItem(
        title: "Agents overview",
        subtitle: "agents",
        icon: "sparkles",
        action: .showAgents
    )

    private static let tidyCommandItem = PaletteItem(
        title: "Tidy up",
        subtitle: "tidy",
        icon: "wind",
        action: .showTidy
    )

    private static let helpCommandItem = PaletteItem(
        title: "Keyboard shortcuts",
        subtitle: "⌘/",
        icon: "questionmark.circle",
        action: .showHelp
    )

    /// Every command, each with what to type (or press) for it.
    private static let allCommandItems: [PaletteItem] = [
        tidyCommandItem,
        PaletteItem(
            title: "New session",
            subtitle: "new <name>",
            icon: TmuxCommandType.newSession.icon,
            action: .command(.newSession)
        ),
        PaletteItem(
            title: "New window",
            subtitle: "window",
            icon: TmuxCommandType.newWindow.icon,
            action: .executeCommand(TmuxCommand(type: .newWindow))
        ),
        PaletteItem(
            title: "Rename session",
            subtitle: "rename <old> to <new>",
            icon: TmuxCommandType.renameSession.icon,
            action: .command(.renameSession)
        ),
        PaletteItem(
            title: "Rename window",
            subtitle: "⌘R",
            icon: TmuxCommandType.renameWindow.icon,
            action: .command(.renameWindow)
        ),
        PaletteItem(
            title: "Move window",
            subtitle: "move <session>",
            icon: TmuxCommandType.moveWindow.icon,
            action: .command(.moveWindow)
        ),
        PaletteItem(
            title: "Kill session",
            subtitle: "kill <name>",
            icon: TmuxCommandType.killSession.icon,
            action: .command(.killSession)
        ),
        helpCommandItem
    ]
}
