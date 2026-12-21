import Darwin
import Foundation

struct CommandResult {
    var exitCode: Int32
    var stdout: String
    var timedOut: Bool
}

enum GitRunner {
    static func findGit() -> String? {
        // Fixture-only seam (`SCOUR_GIT`, compiled out of production): lets
        // contract tests wrap git to simulate tool failures or state flips.
        if let override = TestSeams.env("SCOUR_GIT"), !override.isEmpty,
           FileManager.default.isExecutableFile(atPath: override) {
            return override
        }
        let candidates = ["/usr/bin/git", "/usr/local/bin/git", "/opt/homebrew/bin/git"]
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) { return c }
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in pathEnv.split(separator: ":") {
            let p = String(dir) + "/git"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// Run a command with a timeout. Fail-closed: callers treat non-zero /
    /// timeout / spawn failure as "unsafe".
    static func run(executable: String, args: [String], timeoutSeconds: Double = 10) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return CommandResult(exitCode: -1, stdout: "", timedOut: false)
        }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        let reader = outPipe.fileHandleForReading.availableDataAsync()
        while process.isRunning {
            if Date() > deadline {
                process.terminate()
                // Give it a moment, then force-kill.
                let killDeadline = Date().addingTimeInterval(1)
                while process.isRunning && Date() < killDeadline {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
                return CommandResult(exitCode: -1, stdout: "", timedOut: true)
            }
            Thread.sleep(forTimeInterval: 0.002)
        }
        process.waitUntilExit()
        let data = reader()
        let text = String(decoding: data, as: UTF8.self)
        return CommandResult(exitCode: process.terminationStatus, stdout: text, timedOut: false)
    }
}

extension FileHandle {
    func availableDataAsync() -> () -> Data {
        // Read with a tiny poll so a chatty child cannot deadlock on a full
        // pipe while we wait for exit. Data volume here is small (git status).
        let handle = self
        let box = DataBox()
        let thread = Thread {
            let data = handle.readDataToEndOfFile()
            box.set(data)
        }
        thread.start()
        return {
            // Wait briefly for the reader thread to publish EOF data;
            // returning early could truncate git output (fail-open risk).
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if let d = box.get() { return d }
                Thread.sleep(forTimeInterval: 0.005)
            }
            return box.get() ?? Data()
        }
    }
}

final class DataBox: @unchecked Sendable {
    private var data: Data?
    private let lock = NSLock()
    func set(_ d: Data) { lock.lock(); data = d; lock.unlock() }
    func get() -> Data? { lock.lock(); defer { lock.unlock() }; return data }
}

/// Git safety guard (SPEC: strict guard). All checks must pass.
enum GitGuard {
    struct Verdict {
        var ok: Bool
        var reason: String
    }

    /// Result of the git-tracked-path guard (fail-closed on git failure).
    struct TrackedVerdict {
        /// True only when git proved there are NO entries in the index at or
        /// below the queried path.
        var clear: Bool
        var reason: String
    }

    static func evaluate(repo: String, git: String?) -> Verdict {
        guard let git else { return Verdict(ok: false, reason: "git not available; failing closed") }
        func run(_ args: [String]) -> CommandResult {
            GitRunner.run(executable: git, args: ["-C", repo] + args)
        }
        let status = run(["status", "--porcelain"])
        if status.timedOut || status.exitCode != 0 {
            return Verdict(ok: false, reason: "git status failed in \(repo); failing closed")
        }
        if !status.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return Verdict(ok: false, reason: "uncommitted or untracked changes in \(repo)")
        }
        let stash = run(["stash", "list"])
        if stash.timedOut || stash.exitCode != 0 {
            return Verdict(ok: false, reason: "git stash list failed in \(repo); failing closed")
        }
        if !stash.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return Verdict(ok: false, reason: "stash entries exist in \(repo)")
        }
        let remotes = run(["remote"])
        if remotes.timedOut || remotes.exitCode != 0 {
            return Verdict(ok: false, reason: "git remote failed in \(repo); failing closed")
        }
        if remotes.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return Verdict(ok: false, reason: "repository \(repo) has no remote; treated as unpushed")
        }
        let unpushed = run(["rev-list", "--branches", "--not", "--remotes"])
        if unpushed.timedOut || unpushed.exitCode != 0 {
            return Verdict(ok: false, reason: "unpushed-commit check failed in \(repo); failing closed")
        }
        if !unpushed.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return Verdict(ok: false, reason: "unpushed commits in \(repo)")
        }
        return Verdict(ok: true, reason: "git state clean and pushed")
    }

    /// Every enclosing repo root for `path` (directories containing `.git`,
    /// which may be a directory or a linked-worktree `.git` file), nearest
    /// first, searching upward no higher than `home` (inclusive). Empty when
    /// the path is clearly not inside any git repo.
    static func enclosingRepos(for path: String, home: String) -> [String] {
        var repos: [String] = []
        let normHome = ScourPaths.normalize(home)
        var cur = ScourPaths.normalize(path)
        while true {
            if ScourPaths.exists(cur + "/.git") { repos.append(cur) }
            if cur == normHome || cur == "/" { break }
            let parent = ScourPaths.parent(of: cur)
            if parent == cur { break }
            cur = parent
        }
        return repos
    }

    /// Nearest enclosing repo root for `path` (a directory containing `.git`),
    /// searching upward no higher than `home` (inclusive). Nil if none.
    static func enclosingRepo(for path: String, home: String) -> String? {
        enclosingRepos(for: path, home: home).first
    }

    /// Path-scoped index query: is ANY path at or below `relativePath`
    /// tracked in `repo`? Read-only and fresh; uses `git ls-files -z` so
    /// staged additions, ignored untracked files, and entries deleted in the
    /// worktree but still in index/HEAD are handled correctly (only index
    /// entries are reported, missing worktree files included). The literal,
    /// case-insensitive pathspec avoids glob interpretation of names like
    /// `Task[1].xcresult` and fails closed on case-only collisions.
    /// Empty `relativePath` means the candidate is the repo root itself and
    /// queries the whole index.
    static func checkTracked(repo: String, relativePath: String, git: String?) -> TrackedVerdict {
        guard let git else {
            return TrackedVerdict(clear: false, reason: "git not available; cannot verify path is not git-tracked; failing closed")
        }
        var args = ["-C", repo, "ls-files", "-z"]
        if !relativePath.isEmpty {
            args += ["--", ":(icase,literal)\(relativePath)"]
        }
        let result = GitRunner.run(executable: git, args: args)
        if result.timedOut || result.exitCode != 0 {
            return TrackedVerdict(clear: false, reason: "git tracked-file check failed in \(repo); failing closed")
        }
        if !result.stdout.isEmpty {
            return TrackedVerdict(clear: false, reason: "git-tracked files inside — not disposable (tracked in \(repo))")
        }
        return TrackedVerdict(clear: true, reason: "")
    }

    /// Path-scoped status query (the narrow guard for regenerable in-repo
    /// artifacts): is there ANY non-ignored untracked or modified entry at
    /// or below `relativePath` in `repo`? Ignored files (e.g. a gitignored
    /// `target/`) are not reported and never block; repo-wide dirt outside
    /// the pathspec is invisible to this query. Clean tracked files are not
    /// reported either — `checkTracked` covers those. Fail-closed on any
    /// git failure/timeout. Empty `relativePath` queries the whole repo.
    static func checkUntrackedNonIgnored(repo: String, relativePath: String, git: String?) -> TrackedVerdict {
        guard let git else {
            return TrackedVerdict(clear: false, reason: "git not available; cannot verify path contains no non-ignored untracked files; failing closed")
        }
        var args = ["-C", repo, "status", "--porcelain=v1", "-z", "--untracked-files=all"]
        if !relativePath.isEmpty {
            args += ["--", ":(icase,literal)\(relativePath)"]
        }
        let result = GitRunner.run(executable: git, args: args)
        if result.timedOut || result.exitCode != 0 {
            return TrackedVerdict(clear: false, reason: "git untracked-file check failed in \(repo); failing closed")
        }
        if !result.stdout.isEmpty {
            return TrackedVerdict(clear: false, reason: "non-ignored untracked or modified files inside — not disposable (in \(repo))")
        }
        return TrackedVerdict(clear: true, reason: "")
    }
}
