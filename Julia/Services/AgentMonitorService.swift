import AppKit
import BeeperKit
import Foundation
import Observation

/// Watches agent state in the background so julia can signal without being
/// asked: the menu bar badge shows how many Claudes are waiting unseen,
/// and the jump hotkey walks through them.
///
/// "Waiting" alone would badge forever — a Claude at rest is always at a
/// prompt, and visiting it doesn't change that. The badge therefore uses
/// unread semantics: an agent counts until the user has *looked* at it
/// (jumped there, or had it as the current window) since it last asked.
@MainActor
@Observable
final class AgentMonitorService {
    /// Waiting agent windows the user hasn't seen yet, longest wait first.
    private(set) var waitingWindows: [TmuxWindow] = []

    var waitingCount: Int { waitingWindows.count }

    /// Every window as of the last scan, with its agent's state filled
    /// in. What the switcher draws from, so it never waits on a scan.
    private(set) var windows: [TmuxWindow] = []

    /// Set by the app so waits can become system notifications.
    var notifications: NotificationService?

    private let visitHistory: VisitHistoryService

    init(visitHistory: VisitHistoryService) {
        self.visitHistory = visitHistory
    }

    private let tmuxService = TmuxService()
    private let beeperMonitor = BeeperMonitor()
    private var monitorTask: Task<Void, Never>?
    private var beeperTask: Task<Void, Never>?
    private var appSwitchTask: Task<Void, Never>?
    /// When the user last looked at each window; disk-backed so a julia
    /// restart doesn't resurrect the badge for already-seen asks.
    private let seenLedger = SeenLedgerService()
    /// The ask each window was last notified about, to notify once per ask.
    private var notifiedAskAt: [String: Date] = [:]
    /// The cache expiry each window was last warned about, to warn once
    /// per expiry.
    private var notifiedCacheExpiry: [String: Date] = [:]
    /// True while the palette is on screen. Banners hold while it's up —
    /// the palette already narrates state flips in front of the user, so
    /// a banner on top is pure interruption. An ask still waiting when
    /// the palette hides banners then: closing without acting is the
    /// "walked away" case the banner exists for.
    private var isPaletteVisible = false
    /// Asks on the current window that have gone unanswered past the
    /// nudge delay. Not part of waitingWindows — the user is on them, so
    /// they don't badge or list — but they do banner: front and center
    /// isn't always looked at.
    private var overdueCurrentAsks: [TmuxWindow] = []
    /// Fallback cadence for sessions not reporting through beeper hooks;
    /// hook-reporting sessions update the instant their state changes.
    private static let scanInterval: Duration = .seconds(30)

    func start() {
        guard monitorTask == nil else { return }
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.scan()
                try? await Task.sleep(for: Self.scanInterval)
            }
        }

        // Waiting semantics depend on which app is front (a current
        // window behind Chrome notifies; in front it defers), so app
        // switches rescan right away instead of riding the 30s tick.
        appSwitchTask = Task { [weak self] in
            let activations = NSWorkspace.shared.notificationCenter
                .notifications(named: NSWorkspace.didActivateApplicationNotification)
            for await _ in activations {
                await self?.scan()
            }
        }

        try? beeperMonitor.start()
        beeperTask = Task { [weak self] in
            guard let changes = self?.beeperMonitor.changes else { return }
            for await _ in changes {
                // Hooks fire in quick bursts (Stop right after PostToolUse);
                // let them settle before rescanning.
                try? await Task.sleep(for: .milliseconds(200))
                await self?.scan()
            }
        }
    }

    func stop() {
        monitorTask?.cancel()
        monitorTask = nil
        beeperTask?.cancel()
        beeperTask = nil
        appSwitchTask?.cancel()
        appSwitchTask = nil
        beeperMonitor.stop()
    }

    func paletteDidShow() {
        isPaletteVisible = true
    }

    /// Releases held banners by rescanning rather than posting from the
    /// current state: a jump from the palette makes its target the
    /// current window, but until a scan runs the target still sits in
    /// waitingWindows — posting directly would banner the very agent the
    /// user just went to. The settle delay lets the tmux switch land
    /// before the scan reads who is current.
    func paletteDidHide() {
        isPaletteVisible = false
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            await self?.scan()
        }
    }

    /// Switches to the unseen agent that has been waiting longest and marks
    /// it seen — the badge decrements immediately, and the next press
    /// naturally moves to the next one in the queue. With nobody waiting
    /// it goes back to the window the user was in before, so the key
    /// always leads somewhere.
    func jumpToNext() {
        guard let target = nextWaiting ?? backTarget else { return }
        jump(toSession: target.sessionName, windowIndex: target.index)
    }

    /// Windows in the order the user was last in them: the current one
    /// first, then most recent visit first. Windows julia never saw a
    /// visit to follow, by their own last activity.
    /// - Parameter currentId: the current window when the caller has
    ///   asked tmux more recently than the last scan did.
    func recentWindows(currentId: String? = nil) -> [TmuxWindow] {
        let currentId = currentId ?? windows.first(where: \.isCurrent)?.id
        func rank(_ window: TmuxWindow) -> (Int, Date) {
            if window.id == currentId { return (2, .distantFuture) }
            if let visited = visitHistory.lastVisit(id: window.id) { return (1, visited) }
            return (0, window.lastActivity ?? .distantPast)
        }
        return windows
            .map { (window: $0, rank: rank($0)) }
            .sorted { $0.rank > $1.rank }
            .map(\.window)
    }

    /// Where the jump key goes when nobody is waiting: the window the
    /// user was in before this one. Nil until julia has seen a visit —
    /// a guess from pane activity isn't "back".
    private var backTarget: TmuxWindow? {
        recentWindows().first {
            !$0.isCurrent && visitHistory.lastVisit(id: $0.id) != nil
        }
    }

    /// Brings the terminal hosting the tmux client forward. A jump the
    /// user can't see isn't a jump: the tmux switch lands behind
    /// whatever app is frontmost unless the terminal comes with it.
    private func raiseTerminal() async {
        TerminalFocusService.activateTerminal(hostingClientPid: await tmuxService.attachedClientPid())
    }

    private func scan() async {
        guard let sessions = try? await tmuxService.listSessions() else {
            waitingWindows = []
            return
        }
        let windows = sessions.flatMap(\.windows)
        let statuses = await tmuxService.agentActivities(in: windows)
        self.windows = windows.map { window in
            guard let status = statuses[window.id] else { return window }
            var window = window
            window.agentActivity = status.activity
            window.agentMessage = status.message
            window.agentSince = status.since
            window.agentPaneId = status.paneId
            window.agentTask = status.task
            window.agentContextTokens = status.contextTokens
            window.agentCache = status.cache
            window.isAgentCompacted = status.isCompacted
            return window
        }
        let clientPid = await tmuxService.attachedClientPid()
        let terminalFrontmost = clientPid
            .map(TerminalFocusService.isTerminalFrontmost(hostingClientPid:)) ?? false

        // Being on a window counts as seeing it only while the terminal
        // is actually front — behind another app, "current" means
        // nothing is being seen. A live ask never marks seen either:
        // it's answered or it keeps counting.
        for window in windows where window.isCurrent {
            let hasLiveAsk = statuses[window.id].map { $0.activity != .working } ?? false
            if terminalFrontmost && !hasLiveAsk {
                seenLedger.markSeen(window.id)
            }
        }
        seenLedger.prune(keeping: Set(windows.map(\.id)))
        let nudgeDelay = NudgeDelay.saved
        var waiting: [TmuxWindow] = []
        var overdue: [TmuxWindow] = []
        var marks: [String: String] = [:]
        for var window in windows {
            guard let status = statuses[window.id] else { continue }
            guard status.activity != .working else {
                marks[window.id] = StatusLineService.workingMark
                continue
            }
            window.agentActivity = status.activity
            window.agentMessage = status.message
            window.agentSince = status.since
            window.agentTask = status.task
            // Day-old prompts are idle, not waiting; don't badge them.
            guard window.isAwaitingUser else { continue }
            // A question or permission block is marked until answered,
            // seen or not; a finished reply only while unread (below).
            if window.agentActivity == .waitingForPermission {
                marks[window.id] = StatusLineService.permissionMark
            } else if !window.isUnreadReply {
                marks[window.id] = StatusLineService.askMark
            }
            let asked = window.askedAt ?? .distantPast

            if window.isCurrent && terminalFrontmost {
                // The user is watching the ask happen — no banner, no
                // badge. But watching isn't always looking: an ask still
                // unanswered after the nudge delay banners anyway.
                // Beeper-exact ask times only — a scraped ask time is
                // pane activity, which stray output keeps perpetually
                // young. With the terminal behind another app, "current"
                // earns no deferral: fall through and notify like any
                // other window.
                if nudgeDelay != .never, window.agentSince != nil,
                   Date.now.timeIntervalSince(asked) >= nudgeDelay.seconds {
                    overdue.append(window)
                }
                continue
            }

            // Already seen since it asked — the user knows. Windows
            // without beeper's exact timestamps use pane activity as
            // the ask time, and merely visiting one makes Claude
            // redraw — output that lands right after the seen mark and
            // masquerades as a fresh ask. Grant those a grace period.
            let seen = seenLedger[window.id] ?? .distantPast
            let graceAfterSeen: TimeInterval = window.agentSince == nil ? 90 : 0
            guard asked > seen.addingTimeInterval(graceAfterSeen) else { continue }
            waiting.append(window)
        }
        overdueCurrentAsks = overdue
        waitingWindows = waiting
            .sorted { a, b in
                // Urgency tiers: permission blocks a running task, a real
                // ask blocks a decision, a finished reply just waits.
                func tier(_ window: TmuxWindow) -> Int {
                    if window.agentActivity == .waitingForPermission { return 0 }
                    return window.isUnreadReply ? 2 : 1
                }
                let tierA = tier(a)
                let tierB = tier(b)
                if tierA != tierB { return tierA < tierB }
                return (a.askedAt ?? .distantPast) < (b.askedAt ?? .distantPast)
            }

        postNotifications()
        postCacheWarnings(windows: windows, statuses: statuses)

        for window in waitingWindows where window.isUnreadReply {
            marks[window.id] = StatusLineService.unreadMark
        }
        // The same window the jump hotkey would pick, so the status line
        // never promises a different destination than the key delivers.
        let next = nextWaiting
        let back = next == nil ? backTarget : nil
        await tmuxService.publishStatusLine(
            StatusLineService.entries(
                windows: windows,
                marks: marks,
                next: next ?? back,
                cacheClose: Set(statuses.filter { $0.value.cache?.isClose() == true }.keys),
                cold: Set(statuses.filter { $0.value.cache?.isCostlyCold() == true }.keys),
                compacted: Set(statuses.filter(\.value.isCompacted).keys)
            ),
            go: StatusLineService.goText(
                for: next,
                back: back,
                currentSession: windows.first(where: \.isCurrent)?.sessionName
            )
        )
    }

    /// Where the jump hotkey goes: the most urgent unseen agent that
    /// isn't the window the user is already on.
    private var nextWaiting: TmuxWindow? {
        waitingWindows.first(where: { !$0.isCurrent }) ?? waitingWindows.first
    }

    /// Rescans outside the regular cadence, for when something julia
    /// can't otherwise observe has changed — a native window switch.
    func rescan() {
        Task { [weak self] in
            await self?.scan()
        }
    }

    /// One notification per ask, honoring the user's notification mode;
    /// answered or seen windows get their banners withdrawn.
    private func postNotifications() {
        guard let notifications else { return }
        let mode = NotificationMode.saved

        if mode != .off && !isPaletteVisible {
            for window in waitingWindows + overdueCurrentAsks {
                if mode == .permissionRequests && window.agentActivity != .waitingForPermission {
                    continue
                }
                let asked = window.askedAt ?? .distantPast
                guard notifiedAskAt[window.id] != asked else { continue }
                notifiedAskAt[window.id] = asked

                let fallback = window.agentActivity == .waitingForPermission
                    ? "Needs permission to run a tool"
                    : "Finished — ready for you"
                notifications.notify(
                    windowId: window.id,
                    title: window.displayTitle,
                    body: window.agentMessage ?? fallback,
                    sessionName: window.sessionName,
                    windowIndex: window.index
                )
            }
        }

        // Overdue current-window asks count as live: withdrawing a nudge
        // the moment the next scan runs would retract it unanswered.
        let stillLive = Set((waitingWindows + overdueCurrentAsks).map(\.id))
        let resolved = notifiedAskAt.keys.filter { !stillLive.contains($0) }
        if !resolved.isEmpty {
            notifications.withdraw(windowIds: resolved)
            for id in resolved {
                notifiedAskAt[id] = nil
            }
        }
    }

    /// One warning per cache expiry, once it is five minutes away: the
    /// last moment a reply is still cheap. A cache that was refreshed
    /// (the user came back, or the agent ran again) takes its warning
    /// down with it.
    private func postCacheWarnings(windows: [TmuxWindow], statuses: [String: TmuxService.AgentStatus]) {
        guard let notifications else { return }
        let enabled = NotificationMode.saved != .off && !isPaletteVisible

        for window in windows {
            let cache = statuses[window.id]?.cache
            if let warned = notifiedCacheExpiry[window.id], warned != cache?.expiresAt {
                notifications.withdraw(windowIds: [NotificationService.cacheIdentifier(windowId: window.id)])
                notifiedCacheExpiry[window.id] = nil
            }
            guard enabled, let cache, let left = cache.timeLeft(),
                  left <= PromptCacheState.warningWindow,
                  notifiedCacheExpiry[window.id] == nil else { continue }
            notifiedCacheExpiry[window.id] = cache.expiresAt

            let time = cache.expiresAt.formatted(date: .omitted, time: .shortened)
            let minutes = max(1, Int((left / 60).rounded()))
            let cost = cache.recacheTokens.map { " A later reply re-caches \($0 / 1000)k tokens." } ?? ""
            notifications.notify(
                windowId: NotificationService.cacheIdentifier(windowId: window.id),
                title: window.displayTitle,
                body: "Prompt cache goes cold at \(time), in \(minutes == 1 ? "1 minute" : "\(minutes) minutes").\(cost)",
                sessionName: window.sessionName,
                windowIndex: window.index
            )
        }
        let live = Set(windows.map(\.id))
        notifiedCacheExpiry = notifiedCacheExpiry.filter { live.contains($0.key) }
    }

    /// Switches to a specific window, e.g. from a clicked notification or
    /// the menu bar's waiting list, with the same badge semantics as the
    /// jump hotkey: going there is seeing it.
    func jump(toSession sessionName: String, windowIndex: Int) {
        if let target = waitingWindows.first(where: {
            $0.sessionName == sessionName && $0.index == windowIndex
        }) {
            seenLedger.markSeen(target.id)
            waitingWindows.removeAll { $0.id == target.id }
        }
        // Recorded here, not left to the tmux hooks: the order has to be
        // right for the very next press, and without the hooks julia's
        // own jumps are all it sees.
        if let window = windows.first(where: {
            $0.sessionName == sessionName && $0.index == windowIndex
        }) {
            // Without the hooks nothing ever recorded the window being
            // left, and "back" would have nowhere to point.
            if !VisitIngestService.isAuthorized,
               let leaving = windows.first(where: \.isCurrent), leaving.id != window.id {
                visitHistory.recordVisit(id: leaving.id, at: .now.addingTimeInterval(-1))
            }
            visitHistory.recordVisit(id: window.id)
        }
        Task {
            try? await tmuxService.switchToWindow(
                sessionName: sessionName,
                windowIndex: windowIndex
            )
            await raiseTerminal()
            // Which window is current just changed, and the status line
            // and the next press both depend on it.
            await scan()
        }
    }
}
