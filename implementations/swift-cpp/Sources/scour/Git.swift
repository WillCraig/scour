import Darwin
import Foundation

struct CommandResult {
    var exitCode: Int32
    var stdout: String
    var timedOut: Bool
}

enum GitRunner {
    static func findGit() -> String? {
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

    /// Nearest enclosing repo root for `path` (a directory containing `.git`),
    /// searching upward no higher than `home` (inclusive). Nil if none.
    static func enclosingRepo(for path: String, home: String) -> String? {
        var cur = ScourPaths.normalize(path)
        while true {
            if ScourPaths.exists(cur + "/.git") { return cur }
            if cur == home || cur == "/" { return nil }
            let parent = ScourPaths.parent(of: cur)
            if parent == cur { return nil }
            cur = parent
        }
    }
}
