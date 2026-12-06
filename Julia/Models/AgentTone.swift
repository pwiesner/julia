import Foundation

/// What an agent window's icon is saying, as a role. Views ask the theme
/// for the role's colour and never name a hue.
enum AgentTone: Sendable {
    case working
    /// Asked the user something.
    case ask
    /// Finished a reply the user hasn't read.
    case unread
    case permission
    /// At rest with nothing new to say.
    case idle
}
