import Observation

/// What the switcher is showing while its modifier is held: a handful
/// of windows, most recently used first, and which one a release would
/// land on.
@MainActor
@Observable
final class SwitcherState {
    private(set) var windows: [TmuxWindow] = []
    private(set) var selection = 0
    private(set) var isActive = false

    var selected: TmuxWindow? {
        windows.indices.contains(selection) ? windows[selection] : nil
    }

    /// With one session a window's number is enough; with several, the
    /// number alone could be any of them.
    private var spansSessions: Bool {
        Set(windows.map(\.sessionName)).count > 1
    }

    func begin(with windows: [TmuxWindow], selection: Int) {
        self.windows = windows
        self.selection = selection
        isActive = true
    }

    func step(reverse: Bool) {
        guard !windows.isEmpty else { return }
        selection = (selection + (reverse ? -1 : 1) + windows.count) % windows.count
    }

    func end() {
        isActive = false
    }

    /// "7", as the status line numbers it; "work:7" when the strip
    /// reaches into more than one session.
    func number(for window: TmuxWindow) -> String {
        spansSessions ? "\(window.sessionName):\(window.index)" : "\(window.index)"
    }
}
