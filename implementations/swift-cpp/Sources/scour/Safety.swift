import Foundation

struct Item {
    var path: String
    var category: Category
    var bytes: UInt64
    var fileCount: UInt64
    /// Whole days since the newest mtime inside the item; -1 = unknown
    /// (zero/missing newest mtime). Unknown age fails closed (SPEC
    /// invariant 8): such an item never passes an age gate.
    var ageDays: Int
    var safe: Bool
    var reason: String
    /// "root" (inside a named root) or "global" (known cache/worktree
    /// locations outside the named roots; requires the global opt-in).
    var scope: String = "root"
    /// Path of the ancestor candidate containing this item, when nested.
    /// Contained items are excluded from summary byte totals so a clone
    /// and its `.build` are never double-counted, and the family shares
    /// one effective verdict (`safe` here is post-family-rule; see
    /// `applyContainmentSafety` in main.swift, #14).
    var containedBy: String? = nil
    /// True only for the pnpm store: reclaimable solely via
    /// `pnpm store prune`, never by wholesale deletion.
    var pruneOnly: Bool = false
    var deleted: Bool? = nil
    var isSymlink: Bool = false
    /// Selection-mode verdict (SPEC "Selection"): nil when no selection
    /// was given, else whether the item is in the requested selection.
    var selected: Bool? = nil
    /// True when the item was named by an explicit selection path (as
    /// opposed to category expansion). Path-selected unsafe items are
    /// refused per-item; category-only unsafe items are simply absent.
    var pathSelected: Bool = false
}

final class SafetyEvaluator: @unchecked Sendable {
    let home: String
    let roots: [String]
    let protectedPaths: [String]
    let scratchDirs: [String]
    let includeGlobal: Bool
    let git: String?
    var gitCache: [String: GitGuard.Verdict] = [:]

    init(home: String, roots: [String], protectedPaths: [String], scratchDirs: [String], includeGlobal: Bool, git: String?) {
        self.home = home
        self.roots = roots
        self.protectedPaths = protectedPaths
        self.scratchDirs = scratchDirs
        self.includeGlobal = includeGlobal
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
        // The pnpm store is prune-only: deleting it wholesale breaks store
        // integrity for every pnpm project. Its reclaimable size is
        // whatever `pnpm store prune` reports, which scour does not guess.
        if category == .pnpmStore {
            return (false, "pnpm store is prune-only: run `pnpm store prune` to reclaim unreferenced packages (reclaimable is prune-bounded/unknown); never wholesale-deleted")
        }
        // Zero/unknown newest mtime => age unknown => unsafe. An unknown
        // age must never pass an age gate (the 20799-day fail-open bug).
        if ageDays < 0 {
            return (false, "age unknown (no trustworthy newest modification time); failing closed")
        }
        // Scope confinement: nothing outside the named roots is deletable
        // unless the global opt-in was given, and even then it must sit in
        // a known global location (or be a worktree/scratch candidate).
        let insideRoots = roots.contains { ScourPaths.isInside(child: p, parent: $0) }
        if !insideRoots {
            if !includeGlobal {
                return (false, "outside named root(s); pass --include-global-caches to include global scope")
            }
            let insideKnownGlobal = knownBases().contains { ScourPaths.isInside(child: p, parent: $0) }
                || category == .gitWorktree
                || category == .scratchClone
            if !insideKnownGlobal {
                return (false, "outside named roots and known global locations")
            }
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
