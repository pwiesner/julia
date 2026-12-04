import Foundation

/// Proposes names for a tmux window from what julia already knows about
/// it: Claude's live task title, the worktree's note and name, the
/// branch, the last prompt, the project. Instant and local — the
/// rename screen lists these, with Claude's own suggestion on request.
enum WindowNameSuggester {
    /// Most informative first, deduplicated, never the current name.
    static func suggestions(for window: TmuxWindow, limit: Int = 5) -> [String] {
        let candidates: [String?] = [
            window.titleTask.flatMap(shortened),
            window.gitDescription.flatMap(shortened),
            window.worktree?.name,
            window.gitBranch.flatMap { trunkBranches.contains($0) ? nil : $0 },
            window.agentTask.flatMap(shortened),
            window.projectName
        ]
        var seen: Set<String> = [window.name.lowercased()]
        var names: [String] = []
        for candidate in candidates.compactMap(\.self) where seen.insert(candidate.lowercased()).inserted {
            names.append(candidate)
        }
        return Array(names.prefix(limit))
    }

    /// A branch named after the trunk says nothing about the work.
    private static let trunkBranches: Set = ["main", "master", "develop", "trunk", "HEAD"]

    /// The longest a sentence-derived name gets: enough for a tmux status
    /// bar entry to stay readable next to its neighbours.
    private static let maxWords = 4
    private static let maxLength = 32

    /// A sentence ("Improve movie title matching.") cut down to a name
    /// ("improve movie title matching"): lowercased, punctuation dropped,
    /// at most a few words. Nil when nothing usable is left.
    static func shortened(_ text: String) -> String? {
        let words = text
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }
            .filter { !$0.isEmpty }
        var name = ""
        for word in words.prefix(maxWords) {
            let next = name.isEmpty ? word : "\(name) \(word)"
            guard next.count <= maxLength else { break }
            name = next
        }
        return name.isEmpty ? nil : name
    }
}
