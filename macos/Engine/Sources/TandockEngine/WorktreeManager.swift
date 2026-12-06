import Foundation

public struct TandockWorktreeSetupConfig: Codable, Equatable, Sendable {
    public let symlinks: [String]

    public init(symlinks: [String] = []) {
        self.symlinks = symlinks
    }
}

public struct TandockWorktreeInfo: Equatable, Sendable {
    public let worktreePath: String
    public let branchName: String
    public let baseCommit: String
    public let symlinkedFiles: [String]

    public init(
        worktreePath: String,
        branchName: String,
        baseCommit: String,
        symlinkedFiles: [String] = []
    ) {
        self.worktreePath = worktreePath
        self.branchName = branchName
        self.baseCommit = baseCommit
        self.symlinkedFiles = symlinkedFiles
    }
}

public enum TandockWorktreeError: LocalizedError, Equatable, Sendable {
    case notAGitRepository(String)
    case gitCommandFailed(command: String, stderr: String)

    public var errorDescription: String? {
        switch self {
        case let .notAGitRepository(path):
            "Not a Git repository: \(path)"
        case let .gitCommandFailed(command, stderr):
            "Git command failed (\(command)): \(stderr)"
        }
    }
}

public struct TandockWorktreeManager: Sendable {
    public init() {}

    public func isGitRepository(at path: String) -> Bool {
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return false }
        let result = runGit(["-C", path, "rev-parse", "--is-inside-work-tree"])
        return result.exitCode == 0 && result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    public func currentCommit(at path: String) -> String? {
        guard isGitRepository(at: path) else { return nil }
        let result = runGit(["-C", path, "rev-parse", "HEAD"])
        guard result.exitCode == 0 else { return nil }
        let sha = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return sha.isEmpty ? nil : sha
    }

    public func gitStatusPorcelain(at path: String) -> String {
        guard isGitRepository(at: path) else { return "" }
        let result = runGit(["-C", path, "status", "--porcelain"])
        guard result.exitCode == 0 else { return "" }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func gitDiff(at path: String) -> String {
        guard isGitRepository(at: path) else { return "" }

        var sections: [String] = []
        let tracked = runGit(["-C", path, "diff", "HEAD"])
        if tracked.exitCode == 0 {
            let trimmed = tracked.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                sections.append(trimmed)
            }
        } else {
            // Fallback for repos without HEAD commit yet
            let unstaged = runGit(["-C", path, "diff"])
            let trimmed = unstaged.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                sections.append(trimmed)
            }
        }

        let untracked = runGit(["-C", path, "ls-files", "--others", "--exclude-standard"])
        if untracked.exitCode == 0 {
            let files = untracked.stdout
                .split(separator: "\n")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !files.isEmpty {
                let rootURL = URL(fileURLWithPath: path, isDirectory: true)
                for file in files.prefix(20) {
                    let fileURL = rootURL.appendingPathComponent(file)
                    if let content = try? String(contentsOf: fileURL, encoding: .utf8) {
                        let snippet = String(content.prefix(4_000))
                        sections.append("diff --git a/\(file) b/\(file)\nnew file (untracked)\n\(snippet)")
                    } else {
                        sections.append("new file (untracked): \(file)")
                    }
                }
            }
        }

        return sections.joined(separator: "\n\n")
    }

    public func createWorktree(
        repoPath: String,
        todoID: String,
        worktreesDirectory: URL
    ) throws -> TandockWorktreeInfo {
        guard isGitRepository(at: repoPath), let baseCommit = currentCommit(at: repoPath) else {
            throw TandockWorktreeError.notAGitRepository(repoPath)
        }

        let fm = FileManager.default
        try fm.createDirectory(at: worktreesDirectory, withIntermediateDirectories: true)

        let shortID = String(todoID.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
        let branchName = "tandock/task-\(shortID)"
        let worktreeURL = worktreesDirectory.appendingPathComponent(todoID, isDirectory: true).standardizedFileURL

        if fm.fileExists(atPath: worktreeURL.path) {
            try? fm.removeItem(at: worktreeURL)
        }

        let addResult = runGit([
            "-C", repoPath,
            "worktree", "add",
            "-b", branchName,
            worktreeURL.path,
            baseCommit
        ])
        guard addResult.exitCode == 0 else {
            throw TandockWorktreeError.gitCommandFailed(
                command: "git worktree add",
                stderr: addResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        let symlinked = applyWorktreeSetup(repoPath: repoPath, worktreeURL: worktreeURL)

        return TandockWorktreeInfo(
            worktreePath: worktreeURL.path,
            branchName: branchName,
            baseCommit: baseCommit,
            symlinkedFiles: symlinked
        )
    }

    public func removeWorktree(repoPath: String, worktreePath: String) throws {
        let fm = FileManager.default
        if isGitRepository(at: repoPath) {
            let removeResult = runGit(["-C", repoPath, "worktree", "remove", "--force", worktreePath])
            if removeResult.exitCode != 0 && fm.fileExists(atPath: worktreePath) {
                try fm.removeItem(atPath: worktreePath)
            }
            _ = runGit(["-C", repoPath, "worktree", "prune"])
        } else if fm.fileExists(atPath: worktreePath) {
            try fm.removeItem(atPath: worktreePath)
        }
    }

    private func applyWorktreeSetup(repoPath: String, worktreeURL: URL) -> [String] {
        let fm = FileManager.default
        let repoURL = URL(fileURLWithPath: repoPath, isDirectory: true).standardizedFileURL
        let setupURL = repoURL
            .appendingPathComponent(".tandock", isDirectory: true)
            .appendingPathComponent("worktree_setup.json")

        guard fm.fileExists(atPath: setupURL.path),
              let data = try? Data(contentsOf: setupURL),
              let config = try? JSONDecoder().decode(TandockWorktreeSetupConfig.self, from: data) else {
            return []
        }

        var linked: [String] = []
        for rawRel in config.symlinks {
            let rel = rawRel.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rel.isEmpty,
                  !rel.hasPrefix("/"),
                  !rel.split(separator: "/").contains("..") else {
                continue
            }

            let sourceURL = repoURL.appendingPathComponent(rel)
            let destURL = worktreeURL.appendingPathComponent(rel)
            guard fm.fileExists(atPath: sourceURL.path),
                  !fm.fileExists(atPath: destURL.path) else {
                continue
            }

            do {
                try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: destURL.path, withDestinationPath: sourceURL.path)
                linked.append(rel)
            } catch {
                continue
            }
        }
        return linked
    }

    private struct GitCommandOutput {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private func runGit(_ arguments: [String]) -> GitCommandOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return GitCommandOutput(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        // Read stdout & stderr concurrently to avoid pipe buffer deadlocks
        let group = DispatchGroup()
        let outBox = DataBox()
        let errBox = DataBox()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        process.waitUntilExit()
        group.wait()

        return GitCommandOutput(
            exitCode: process.terminationStatus,
            stdout: String(decoding: outBox.data, as: UTF8.self),
            stderr: String(decoding: errBox.data, as: UTF8.self)
        )
    }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}
