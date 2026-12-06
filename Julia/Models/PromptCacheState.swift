import Foundation

/// When an agent's prompt cache expires, as Claude Code reports it to
/// the session's status line. Past the expiry the next turn writes the
/// whole conversation to the cache again, which on a long thread costs
/// what dozens of warm turns do.
struct PromptCacheState: Sendable, Hashable {
    let expiresAt: Date
    let isWarm: Bool
    /// Tokens the next turn re-caches if it arrives cold.
    let recacheTokens: Int?

    /// How long before expiry the status line starts marking the window.
    static let closeWindow: TimeInterval = 10 * 60
    /// How long before expiry julia posts a notification.
    static let warningWindow: TimeInterval = 5 * 60

    func timeLeft(now: Date = .now) -> TimeInterval? {
        guard isWarm else { return nil }
        let left = expiresAt.timeIntervalSince(now)
        return left > 0 ? left : nil
    }

    /// Still warm, but not for long.
    func isClose(now: Date = .now) -> Bool {
        timeLeft(now: now).map { $0 <= Self.closeWindow } ?? false
    }
}
