import Foundation

/// The hold-and-tap window switcher. The first press of its hotkey picks
/// the window the user was in before; each further press while the
/// modifiers stay down moves along, and letting go lands there. A quick
/// tap is over before anything is drawn, so "back" costs one keystroke.
@MainActor
final class SwitcherController {
    /// Runs when a switch begins, for whatever must get out of the way.
    var onBegin: (() -> Void)?

    private let monitor: AgentMonitorService
    private let hotkeys: HotkeyService
    private let tmux = TmuxService()
    private let window = SwitcherWindowController()
    private let state = SwitcherState()
    private var holdTask: Task<Void, Never>?
    /// The window the user is in, as tmux said when the switch began.
    private var currentId: String?
    /// True between the first press and tmux's answer about where the
    /// user is; presses in that gap queue up rather than start over.
    private var isStarting = false
    private var queuedSteps: [Bool] = []

    /// A switcher past this many windows is a list to read, which is
    /// the palette's job.
    private static let windowLimit = 7
    /// A tap shorter than this never shows the strip.
    private static let showDelay: Duration = .milliseconds(150)
    private static let pollInterval: Duration = .milliseconds(15)

    init(monitor: AgentMonitorService, hotkeys: HotkeyService) {
        self.monitor = monitor
        self.hotkeys = hotkeys
    }

    func step(reverse: Bool) {
        if state.isActive {
            state.step(reverse: reverse)
        } else if isStarting {
            queuedSteps.append(reverse)
        } else {
            isStarting = true
            Task {
                // The last scan's idea of the current window can be a
                // switch behind; everything here is relative to it.
                begin(currentId: await tmux.currentWindowId(), reverse: reverse)
            }
        }
    }

    private func begin(currentId: String?, reverse: Bool) {
        defer {
            isStarting = false
            queuedSteps = []
        }
        let windows = Array(monitor.recentWindows(currentId: currentId).prefix(Self.windowLimit))
        guard windows.count > 1 else { return }

        // The current window leads the strip, so the first press skips
        // it. If tmux couldn't say where the user is, nothing is skipped.
        let leadsWithCurrent = windows.first?.id == currentId
        self.currentId = currentId
        state.begin(
            with: windows,
            selection: reverse ? windows.count - 1 : (leadsWithCurrent ? 1 : 0)
        )
        for queued in queuedSteps {
            state.step(reverse: queued)
        }

        onBegin?()
        let hotkey = Hotkey.savedSwitcher
        hotkeys.update(.switcherCancel, hotkey: hotkey.escape)
        holdTask = Task { [weak self] in
            await self?.waitForRelease(of: hotkey)
        }
    }

    /// Carbon reports hotkey presses but not modifier releases, and
    /// watching key events system-wide needs Accessibility permission.
    /// The keyboard's current state is free to read, so poll it for as
    /// long as the switch lasts.
    private func waitForRelease(of hotkey: Hotkey) async {
        let showAt = ContinuousClock.now + Self.showDelay
        var isShown = false
        while !Task.isCancelled {
            if !hotkey.areModifiersHeld {
                commit()
                return
            }
            if !isShown, ContinuousClock.now >= showAt {
                window.show(state: state)
                isShown = true
            }
            try? await Task.sleep(for: Self.pollInterval)
        }
    }

    private func commit() {
        let target = state.selected
        end()
        guard let target, target.id != currentId else { return }
        monitor.jump(toSession: target.sessionName, windowIndex: target.index)
    }

    func cancel() {
        guard state.isActive else { return }
        holdTask?.cancel()
        end()
    }

    private func end() {
        holdTask = nil
        window.hide()
        hotkeys.update(.switcherCancel, hotkey: nil)
        state.end()
    }
}
