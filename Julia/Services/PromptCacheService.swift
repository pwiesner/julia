import Foundation

/// Reads the prompt-cache state each Claude Code session's status line
/// leaves behind. Claude Code tells only the status line when a cache
/// expires (the TTL is per session, an hour or five minutes), so the
/// status line script writes one small file per session id and julia
/// reads it here. Sessions whose status line doesn't write the file
/// simply have no state.
enum PromptCacheService {
    private static let directory = URL.homeDirectory.appending(path: ".local/state/julia/prompt-cache")

    /// "1796570000 true 140000" — expiry in epoch seconds, warm flag,
    /// tokens to re-cache if cold.
    static func state(sessionId: String) -> PromptCacheState? {
        let file = directory.appending(path: sessionId)
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let parts = text.split(whereSeparator: \.isWhitespace)
        guard parts.count >= 2, let epoch = TimeInterval(parts[0]) else { return nil }
        let tokens = parts.count >= 3 ? Int(parts[2]) : nil
        return PromptCacheState(
            expiresAt: Date(timeIntervalSince1970: epoch),
            isWarm: parts[1] == "true",
            recacheTokens: tokens.flatMap { $0 > 0 ? $0 : nil }
        )
    }

    /// Ended sessions leave their file behind; drop the ones no live
    /// session claims. A file removed in error costs nothing — the status
    /// line rewrites it within a minute.
    static func prune(keeping sessionIds: Set<String>) {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: directory.path(percentEncoded: false)) else { return }
        for name in names where !name.hasPrefix(".") && !sessionIds.contains(name) {
            try? manager.removeItem(at: directory.appending(path: name))
        }
    }
}
