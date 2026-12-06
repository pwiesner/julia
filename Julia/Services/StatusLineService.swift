import Foundation

/// Turns a scan's results into what the tmux status line shows: a state
/// mark and a meaningful name per window, and the one window julia
/// expects the user to go to next, with the reason.
///
/// Julia only writes `@julia_*` user options. Nothing changes on screen
/// until the user's own status formats refer to them, so how (and
/// whether) any of it is drawn stays with their tmux theme.
enum StatusLineService {
    /// Marks are shapes as well as colours in the user's theme: the bar
    /// has to read without colour.
    static let workingMark = "✻"
    static let askMark = "?"
    static let permissionMark = "!"
    static let unreadMark = "✓"

    /// The mark for an agent's state, for anything drawn to match the
    /// status line. Nil for an agent at rest.
    static func mark(for tone: AgentTone) -> String? {
        switch tone {
        case .working: workingMark
        case .ask: askMark
        case .permission: permissionMark
        case .unread: unreadMark
        case .idle: nil
        }
    }

    /// - Parameters:
    ///   - marks: state mark by window id, for windows that have one.
    ///   - next: the window the jump hotkey would go to, if any.
    ///   - cacheClose: windows whose prompt cache is about to go cold.
    ///   - cold: windows whose cache expired on a costly conversation.
    ///   - compacted: windows whose agent was compacted while unattended.
    static func entries(
        windows: [TmuxWindow],
        marks: [String: String],
        next: TmuxWindow?,
        cacheClose: Set<String>,
        cold: Set<String>,
        compacted: Set<String>
    ) -> [StatusLineEntry] {
        windows.map { window in
            StatusLineEntry(
                windowId: window.id,
                mark: marks[window.id] ?? "",
                name: sanitized(window.displayTitle),
                isNext: window.id == next?.id,
                isCacheClose: cacheClose.contains(window.id),
                isCold: cold.contains(window.id),
                isCompacted: compacted.contains(window.id)
            )
        }
    }

    /// The right-hand summary, shown only for what the window list can't
    /// say itself. A target in the session on screen is already marked
    /// and underlined there, so repeating its number reads as a second,
    /// competing window; only its question is worth the room. A target
    /// in another session isn't in the list at all, so it is named.
    /// When nothing needs the user, it names the window the jump key
    /// goes back to instead, so the key always says where it leads.
    static func goText(for next: TmuxWindow?, back: TmuxWindow?, currentSession: String?) -> String {
        guard let next else {
            guard let back else { return "" }
            let place = back.sessionName == currentSession
                ? "\(back.index)"
                : "\(back.sessionName):\(back.index)"
            return sanitized("back to \(place) \(back.displayTitle)")
        }
        let isOnScreen = next.sessionName == currentSession
        let reason: String? = if next.agentActivity == .waitingForPermission {
            isOnScreen ? nil : "needs permission"
        } else if let ask = next.agentAsk {
            shortened(ask)
        } else {
            isOnScreen ? nil : "unread"
        }
        guard let reason else { return "" }
        return sanitized(isOnScreen ? reason : "\(next.sessionName):\(next.index) · \(reason)")
    }

    private static func shortened(_ text: String, to limit: Int = 28) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        guard line.count > limit else { return line }
        return line.prefix(limit).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// tmux reads "#" as the start of a format or style when it draws the
    /// status line, and a trailing ";" as a command separator when the
    /// value is set.
    private static func sanitized(_ text: String) -> String {
        var cleaned = text.replacing("#", with: "")
        while cleaned.hasSuffix(";") {
            cleaned.removeLast()
        }
        return cleaned
    }
}
