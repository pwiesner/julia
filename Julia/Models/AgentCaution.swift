import Foundation

/// Something about an agent's conversation the user would want to know
/// before replying. Shown as a wash over the palette row, in the same
/// colours as the window's field on the tmux status line.
enum AgentCaution: Sendable {
    /// The prompt cache expires soon; a reply after that re-caches the
    /// whole conversation. The one with a deadline.
    case goingCold
    /// The cache has expired on a conversation big enough that the next
    /// reply is expensive. The one that costs money.
    case cold
    /// Claude Code compacted the conversation by itself since the user's
    /// last prompt. Nothing to be done about it; worth knowing.
    case compacted
}
