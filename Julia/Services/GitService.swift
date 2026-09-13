import Foundation

/// Resolves git info for pane working directories by reading repository
/// files directly — no `git` subprocess, so it's cheap enough to run for
/// every window on each palette refresh.
enum GitService {
    /// Returns the checked-out branch for the repository containing `path`,
    /// walking up parent directories to find the repository root. Returns a
    /// short commit hash for a detached HEAD, nil outside any repository.
    static func currentBranch(forDirectory path: String) -> String? {
        guard let gitDir = findGitDir(startingAt: path),
              let head = try? String(contentsOf: gitDir.appending(path: "HEAD"), encoding: .utf8)
        else { return nil }

        let trimmed = head.trimmingCharacters(in: .whitespacesAndNewlines)
        let refPrefix = "ref: refs/heads/"
        if trimmed.hasPrefix(refPrefix) {
            return String(trimmed.dropFirst(refPrefix.count))
        }
        // Detached HEAD: the file holds a raw commit hash.
        return trimmed.count >= 7 ? String(trimmed.prefix(7)) : nil
    }

    /// Returns the branch's description (`git branch --edit-description`,
    /// stored as `branch.<name>.description` in the repository config) for
    /// the repository containing `path`. That is where `git tree` keeps the
    /// one-line note a worktree was created with. First line only; nil when
    /// unset.
    static func branchDescription(forDirectory path: String, branch: String) -> String? {
        guard let gitDir = findGitDir(startingAt: path),
              let config = try? String(
                contentsOf: commonDir(of: gitDir).appending(path: "config"), encoding: .utf8
              )
        else { return nil }

        let header = "[branch \"\(branch)\"]"
        var inSection = false
        for rawLine in config.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inSection = line == header
                continue
            }
            guard inSection, let equals = line.firstIndex(of: "=") else { continue }
            guard line[..<equals].trimmingCharacters(in: .whitespaces) == "description" else { continue }
            let value = unquoted(line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces))
            let firstLine = value.split(separator: "\n").first.map(String.init) ?? ""
            return firstLine.isEmpty ? nil : firstLine
        }
        return nil
    }

    /// Git config values: backslash escapes apply everywhere (`\n` is a
    /// newline even unquoted), quotes are optional and protect `#` and `;`,
    /// which otherwise start a comment.
    private static func unquoted(_ value: String) -> String {
        var body = Substring(value)
        if body.hasPrefix("\""), body.hasSuffix("\""), body.count >= 2 {
            body = body.dropFirst().dropLast()
        } else if let comment = body.firstIndex(where: { $0 == "#" || $0 == ";" }) {
            body = body[..<comment]
        }
        var result = ""
        var escaped = false
        for character in body {
            if escaped {
                result.append(character == "n" ? "\n" : character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                result.append(character)
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// The directory holding the repository's shared files (config, refs).
    /// A worktree's git directory is private to it and names the shared one
    /// in a `commondir` file; a regular repository's is its own.
    private static func commonDir(of gitDir: URL) -> URL {
        guard let relative = (try? String(contentsOf: gitDir.appending(path: "commondir"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !relative.isEmpty
        else { return gitDir }
        return gitDir.appending(path: relative).standardizedFileURL
    }

    /// Locates the effective git directory for `path`. Handles both regular
    /// repositories (`.git` directory) and worktrees/submodules, where `.git`
    /// is a file containing "gitdir: <actual location>".
    private static func findGitDir(startingAt path: String) -> URL? {
        var dir = URL(filePath: path).standardizedFileURL
        // Walk up by component count: deletingLastPathComponent() never
        // converges at the root (it produces "/..", "/../..", …), so a
        // parent-equality check would loop forever.
        while dir.pathComponents.count > 1 {
            let dotGit = dir.appending(path: ".git")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: dotGit.path(percentEncoded: false), isDirectory: &isDirectory) {
                if isDirectory.boolValue {
                    return dotGit
                }
                // Worktree or submodule: ".git" is a pointer file.
                let gitdirPrefix = "gitdir:"
                guard let firstLine = (try? String(contentsOf: dotGit, encoding: .utf8))?
                          .split(separator: "\n").first.map(String.init),
                      firstLine.hasPrefix(gitdirPrefix)
                else { return nil }
                let target = String(firstLine.dropFirst(gitdirPrefix.count))
                    .trimmingCharacters(in: .whitespaces)
                return URL(filePath: target, relativeTo: dir).standardizedFileURL
            }
            dir = dir.deletingLastPathComponent().standardizedFileURL
        }
        return nil
    }
}
