import Foundation

/// Proposes names for a tmux window from what julia already knows about
/// it: Claude's live task title, the worktree's note and name, the
/// branch, the last prompt, the project. Instant and local — the
/// rename screen lists these, with Claude's own suggestion on request.
enum WindowNameSuggester {
    /// Most informative first, deduplicated, never the current name.
    static func suggestions(for window: TmuxWindow, limit: Int = 5) -> [String] {
        let candidates: [String?] = [
            window.titleTask.flatMap { shortened($0) },
            window.gitDescription.flatMap { shortened($0) },
            window.worktree?.name,
            window.gitBranch.flatMap { trunkBranches.contains($0) ? nil : $0 },
            window.agentTask.flatMap { shortened($0) },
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

    /// The longest name that shows whole in the sidebar's window rows
    /// (about 100pt of 12pt system text). Sentence-derived suggestions
    /// stay within it; branch and worktree names are identifiers, so
    /// they're offered as they are.
    static let sidebarFitLength = 16

    /// A sentence ("Improve movie title matching.") cut down to a name
    /// ("improve movie"): lowercased, punctuation dropped, whole words
    /// only, within the given limits. Nil when nothing usable is left.
    static func shortened(_ text: String, maxWords: Int = 4, maxLength: Int = sidebarFitLength) -> String? {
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
