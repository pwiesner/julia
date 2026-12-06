import Foundation

/// What julia publishes about one window for the tmux status line.
struct StatusLineEntry: Sendable {
    let windowId: String
    /// One character for the agent's state; empty for windows with
    /// nothing to report.
    let mark: String
    let name: String
    /// True for the one window julia expects the user to go to next.
    let isNext: Bool
    /// True while the agent's prompt cache is warm but about to expire.
    let isCacheClose: Bool
    /// True when the cache has expired on a conversation big enough
    /// that the next reply is expensive.
    let isCold: Bool
    /// True when Claude Code compacted the agent's conversation by
    /// itself and the user hasn't prompted it since.
    let isCompacted: Bool
}
