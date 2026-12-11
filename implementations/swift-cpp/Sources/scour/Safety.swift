import Foundation

struct Item {
    var path: String
    var category: Category
    var bytes: UInt64
    var fileCount: UInt64
    var ageDays: Int
    var safe: Bool
    var reason: String
    var deleted: Bool? = nil
    var isSymlink: Bool = false
}

final class SafetyEvaluator: @unchecked Sendable {
    let home: String
    let roots: [String]
    let protectedPaths: [String]
    let scratchDirs: [String]
    let git: String?
    var gitCache: [String: GitGuard.Verdict] = [:]

    init(home: String, roots: [String], protectedPaths: [String], scratchDirs: [String], git: String?) {
        self.home = home
        self.roots = roots
        self.protectedPaths = protectedPaths
        self.scratchDirs = scratchDirs
        self.git = git
    }

    /// Evaluate git guards for `repos` concurrently (bounded by GCD's pool)
    /// so a scan pays ~one repo's latency, not the sum over all repos.
    func prewarm(repos: [String]) {
        let unique = Array(Set(repos))
        let lock = NSLock()
        let git = self.git
        DispatchQueue.concurrentPerform(iterations: unique.count) { idx in
            let repo = unique[idx]
            let verdict = GitGuard.evaluate(repo: repo, git: git)
            lock.lock()
            self.gitCache[repo] = verdict
            lock.unlock()
        }
    }

    func knownBases() -> [String] {
        [
            home + "/Library/Developer/Xcode/DerivedData",
            home + "/Library/Caches",
            home + "/.cargo",
            home + "/.npm",
            home + "/Library/pnpm",
            home + "/.cache",
        ] + scratchDirs
    }

    /// Returns (safe, reason). Fail-closed: any check that cannot be
    /// completed makes the item unsafe.
    func evaluate(path: String, category: Category, ageDays: Int, ageThreshold: Int, recheck: Bool) -> (Bool, String) {
        let p = ScourPaths.normalize(path)
        if ScourPaths.isSymlink(p) {
            return (false, "symlink candidate is never followed for deletion")
        }
        if p == "/" || p == home || roots.contains(p) {
            return (false, "top-level directory can never be deleted")
        }
        for prot in protectedPaths {
            if ScourPaths.isInside(child: p, parent: prot) {
                return (false, "protected by config rule \(prot)")
            }
            if ScourPaths.isInside(child: prot, parent: p) {
                return (false, "contains protected path \(prot)")
            }
        }
        let insideKnown = roots.contains { ScourPaths.isInside(child: p, parent: $0) }
            || knownBases().contains { ScourPaths.isInside(child: p, parent: $0) }
            || category == .gitWorktree
        if !insideKnown {
            return (false, "outside configured roots and known cache locations")
        }
        if let repo = GitGuard.enclosingRepo(for: p, home: home) {
            let verdict: GitGuard.Verdict
            if !recheck, let cached = gitCache[repo] {
                verdict = cached
            } else {
                verdict = GitGuard.evaluate(repo: repo, git: git)
                if !recheck { gitCache[repo] = verdict }
            }
            if !verdict.ok { return (false, verdict.reason) }
        }
        if ageDays < ageThreshold {
            return (false, "too recent: newest file is \(ageDays)d old, threshold is \(ageThreshold)d")
        }
        return (true, category.displayReason)
    }
}
