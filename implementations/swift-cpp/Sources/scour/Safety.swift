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
    /// True only for report-only categories (issue #8): never safe, never
    /// deleted, even with --apply. The item is visible for totals but
    /// excluded from reclaimable_bytes.
    var reportOnly: Bool = false
    /// Optional browser-cache metadata (issue #5): browser name and whether
    /// the browser was detected running at scan time. Running browsers are
    /// fail-closed unsafe (cache not touched) and re-checked at delete time.
    var browser: String? = nil
    var browserRunning: Bool? = nil
    /// Optional installer metadata (issue #5): lowercase extension
    /// ("dmg", "pkg", "iso").
    var installerType: String? = nil
    /// Optional orphan-leftover metadata (issue #6): inferred owning app
    /// name/bundle id and the match basis, so every candidate is auditable.
    var ownerAppName: String? = nil
    var ownerBundleID: String? = nil
    var matchBasis: String? = nil
    var deleted: Bool? = nil
    /// Apply-mode outcome detail (additive, schema 1): `"trashed"`
    /// (moved to Trash, recoverable, bytes not freed), `"deleted"`
    /// (permanently removed), `"worktree-removed"`, or
    /// `"simulator-deleted"`. Nil outside apply / when not removed.
    var disposition: String? = nil
    /// Destination in Trash when `disposition == "trashed"`, when known.
    var trashPath: String? = nil
    var isSymlink: Bool = false
    /// Selection-mode verdict (SPEC "Selection"): nil when no selection
    /// was given, else whether the item is in the requested selection.
    var selected: Bool? = nil
    /// True when the item was named by an explicit selection path (as
    /// opposed to category expansion). Path-selected unsafe items are
    /// refused per-item; category-only unsafe items are simply absent.
    var pathSelected: Bool = false
    /// Optional iOS-backup metadata (issue #8). Nil for other categories;
    /// when present, `device_name_known`/`backup_date_known` distinguish
    /// readable vs unknown fields (fail-soft per-item, never guess).
    var deviceName: String? = nil
    var deviceNameKnown: Bool = false
    var backupDate: String? = nil
    var backupDateKnown: Bool = false
    /// Optional Time Machine snapshot metadata (issue #8). For
    /// `time-machine-snapshot` items, `snapshotDate` is the parsed date
    /// from the snapshot name (RFC3339) when known; `sizeKnown` is false
    /// when tmutil does not attribute a size (unknown, not estimated).
    var snapshotDate: String? = nil
    var snapshotDateKnown: Bool = false
    var snapshotSizeKnown: Bool = false
    var snapshotName: String? = nil
    /// Simulator-family evidence (v1.1): UDID, simctl state (nil =
    /// unknown), last-used timestamp, runtime and device name. Only set
    /// for `simulator`/`xctest-device` items; emitted as the `simulator`
    /// JSON object so age/state evidence is inspectable from output.
    var simulatorEvidence: SimulatorEvidence? = nil
}

final class SafetyEvaluator: @unchecked Sendable {
    let home: String
    let roots: [String]
    let protectedPaths: [String]
    let scratchDirs: [String]
    let includeGlobal: Bool
    let git: String?
    var gitCache: [String: GitGuard.Verdict] = [:]
    /// Cache for the centralized git-tracked-path guard, keyed by
    /// "repo\u{0}relativePath" (path-scoped `git ls-files` queries, one
    /// query per candidate path per enclosing repo). Scan-time entries are
    /// prewarmed concurrently; deletion-time re-checks (`recheck: true`)
    /// bypass this cache and query fresh.
    var trackedCache: [String: GitGuard.TrackedVerdict] = [:]
    /// Cache for the narrow path-scoped untracked check, same keying and
    /// recheck semantics as `trackedCache`.
    var untrackedCache: [String: GitGuard.TrackedVerdict] = [:]
    /// v1.1 category oracles. Nil oracles fail closed for their
    /// categories. At deletion time callers pass freshly constructed
    /// oracles, so re-checks re-query simctl/ps/current versions.
    let simOracle: SimctlOracle?
    let runningApps: RunningAppsProvider?
    let deviceSupportNewestVersion: [Int]?
    let simulatorFloorDays: Int
    let xctestFloorDays: Int
    /// Known global bases are fixed for the evaluator's lifetime; compute
    /// once instead of rebuilding the array (and re-concatenating paths)
    /// for every candidate verdict.
    private let knownBasePaths: [String]
    /// Lazily built once per evaluator instance. Scan and deletion-time
    /// re-check use separate evaluator instances, so apply re-reads the
    /// installed-app inventory and running-app state fresh (invariant 7).
    var orphanInventoryCache: OrphanInventory? = nil

    init(home: String, roots: [String], protectedPaths: [String], scratchDirs: [String], includeGlobal: Bool, git: String?,
         simOracle: SimctlOracle? = nil, runningApps: RunningAppsProvider? = nil,
         deviceSupportNewestVersion: [Int]? = nil, simulatorFloorDays: Int = 7, xctestFloorDays: Int = 7) {
        self.home = home
        self.roots = roots
        self.protectedPaths = protectedPaths
        self.scratchDirs = scratchDirs
        self.includeGlobal = includeGlobal
        self.git = git
        self.simOracle = simOracle
        self.runningApps = runningApps
        self.deviceSupportNewestVersion = deviceSupportNewestVersion
        self.simulatorFloorDays = simulatorFloorDays
        self.xctestFloorDays = xctestFloorDays
        self.knownBasePaths = [
            home + "/Library/Developer/Xcode/DerivedData",
            home + "/Library/Developer/CoreSimulator",
            home + "/Library/Developer/Xcode/iOS DeviceSupport",
            home + "/Library/Developer/Xcode/XCTestDevices",
            home + "/Library/Caches",
            home + "/Library/Application Support/MobileSync",
            home + "/Library/Logs",
            home + "/.cargo",
            home + "/.npm",
            home + "/Library/pnpm",
            home + "/.cache",
            home + "/.gradle",
            home + "/.m2",
            home + "/.bun",
        ] + scratchDirs
    }

    /// Evaluate git guards for `repos`, and the path-scoped tracked-file
    /// guard for `candidates`, concurrently (bounded by GCD's pool) so a
    /// scan pays ~one repo's latency, not the sum over all repos/candidates.
    /// Queries are path-scoped (`git ls-files -- <path>`) and deduplicated
    /// per (repo, relative path); the full repo index is never scanned once
    /// per candidate.
    func prewarm(repos: [String], candidates: [(path: String, category: Category)] = []) {
        let unique = Array(Set(repos))
        var queries: [String: (repo: String, rel: String)] = [:]
        var untrackedQueries: [String: (repo: String, rel: String)] = [:]
        for cand in candidates {
            for q in trackedQueries(path: cand.path, category: cand.category) {
                queries[q.key] = (q.repo, q.rel)
            }
            if let q = untrackedQuery(path: cand.path, category: cand.category) {
                untrackedQueries[q.key] = (q.repo, q.rel)
            }
        }
        let lock = NSLock()
        let git = self.git
        DispatchQueue.concurrentPerform(iterations: unique.count) { idx in
            let repo = unique[idx]
            let verdict = GitGuard.evaluate(repo: repo, git: git)
            lock.lock()
            self.gitCache[repo] = verdict
            lock.unlock()
        }
        let queryList = Array(queries)
        DispatchQueue.concurrentPerform(iterations: queryList.count) { idx in
            let (key, q) = queryList[idx]
            let verdict = GitGuard.checkTracked(repo: q.repo, relativePath: q.rel, git: git)
            lock.lock()
            self.trackedCache[key] = verdict
            lock.unlock()
        }
        let untrackedList = Array(untrackedQueries)
        DispatchQueue.concurrentPerform(iterations: untrackedList.count) { idx in
            let (key, q) = untrackedList[idx]
            let verdict = GitGuard.checkUntrackedNonIgnored(repo: q.repo, relativePath: q.rel, git: git)
            lock.lock()
            self.untrackedCache[key] = verdict
            lock.unlock()
        }
    }

    /// The narrow guard's single query: nearest enclosing repo only (a
    /// parent repo sees a nested checkout itself as untracked, which says
    /// nothing about the artifact's contents). Nil for repo-deleting
    /// categories (they get the full repo-wide guard instead) and for
    /// candidates with no enclosing repo (current behaviour: no git cost).
    private func untrackedQuery(path: String, category: Category) -> (key: String, repo: String, rel: String)? {
        guard !category.isRepoDeleting else { return nil }
        let p = ScourPaths.normalize(path)
        guard let repo = GitGuard.enclosingRepo(for: p, home: home) else { return nil }
        let rel: String
        if p == repo {
            rel = ""
        } else if p.hasPrefix(repo + "/") {
            rel = String(p.dropFirst(repo.count + 1))
        } else {
            rel = ScourPaths.basename(of: p)
        }
        return ("\(repo)\u{0}\(rel)", repo, rel)
    }

    /// Path-scoped tracked-file queries needed for a candidate across every
    /// enclosing repo (innermost first, then parent repos/gitlinks). A
    /// candidate that IS its own repo root for a whole-repo category
    /// (scratch clone / linked worktree) skips its own index because those
    /// categories delete a complete clean, pushed checkout guarded by the
    /// existing git-state check; parent repos are still queried so a tracked
    /// gitlink can never be removed. For every other candidate, its own or
    /// enclosing repo index entries at or below the path refuse it.
    private func trackedQueries(path: String, category: Category) -> [(key: String, repo: String, rel: String)] {
        let p = ScourPaths.normalize(path)
        let repos = GitGuard.enclosingRepos(for: p, home: home)
        guard !repos.isEmpty else { return [] }
        var out: [(key: String, repo: String, rel: String)] = []
        for repo in repos {
            if repo == p && (category == .scratchClone || category == .gitWorktree) {
                continue
            }
            let rel: String
            if p == repo {
                rel = ""
            } else if p.hasPrefix(repo + "/") {
                rel = String(p.dropFirst(repo.count + 1))
            } else {
                rel = ScourPaths.basename(of: p)
            }
            out.append(("\(repo)\u{0}\(rel)", repo, rel))
        }
        return out
    }

    /// Centralized path-scoped git guard (all destructive categories):
    /// tracked entries in any enclosing repo, plus — for non-repo-deleting
    /// categories — non-ignored untracked/modified entries in the nearest
    /// repo. Returns a refusal reason, or nil when clearly outside any git
    /// repo (no git cost) or git proved the item clear. Fail-closed.
    private func trackedRefusalReason(path: String, category: Category, recheck: Bool) -> String? {
        let queries = trackedQueries(path: path, category: category)
        guard !queries.isEmpty else { return nil }
        for q in queries {
            let verdict: GitGuard.TrackedVerdict
            if !recheck, let cached = trackedCache[q.key] {
                verdict = cached
            } else {
                verdict = GitGuard.checkTracked(repo: q.repo, relativePath: q.rel, git: git)
                if !recheck { trackedCache[q.key] = verdict }
            }
            if !verdict.clear { return verdict.reason }
        }
        // Narrow guard: non-ignored untracked/modified entries at/below the
        // item itself (nearest repo, path-scoped). Ignored build output and
        // repo-wide dirt elsewhere never block; any git error fails closed.
        if let q = untrackedQuery(path: path, category: category) {
            let verdict: GitGuard.TrackedVerdict
            if !recheck, let cached = untrackedCache[q.key] {
                verdict = cached
            } else {
                verdict = GitGuard.checkUntrackedNonIgnored(repo: q.repo, relativePath: q.rel, git: git)
                if !recheck { untrackedCache[q.key] = verdict }
            }
            if !verdict.clear { return verdict.reason }
        }
        return nil
    }

    func knownBases() -> [String] {
        knownBasePaths
    }

    /// Returns (safe, reason). Fail-closed: any check that cannot be
    /// completed makes the item unsafe.
    func evaluate(path: String, category: Category, ageDays: Int, ageThreshold: Int, recheck: Bool) -> (Bool, String) {
        let p = ScourPaths.normalize(path)
        // Explicit CoreDevice/DeviceFS protection (issue #30): belt-and-
        // suspenders regardless of mount detection, in every mode including
        // deletion-time re-check. Never a candidate, never safe.
        if MountGuard.isCoreDevicePath(p, home: home) {
            return (false, MountGuard.coreDeviceReason)
        }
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
        // Device/mount boundary check, re-probed at deletion time (recheck:
        // true) so a device-id change or a path becoming a mount point after
        // the scan refuses deletion here. Time Machine snapshot paths are
        // synthetic (report-only, never a filesystem walk/delete) and skip.
        if category != .timeMachineSnapshot {
            if let refusal = MountGuard.candidateDeviceRefusalReason(
                path: p, home: home, roots: roots, recheck: recheck
            ) {
                return (false, refusal)
            }
        }
        // The pnpm store is prune-only: deleting it wholesale breaks store
        // integrity for every pnpm project. Its reclaimable size is
        // whatever `pnpm store prune` reports, which scour does not guess.
        if category == .pnpmStore {
            return (false, "pnpm store is prune-only: run `pnpm store prune` to reclaim unreferenced packages (reclaimable is prune-bounded/unknown); never wholesale-deleted")
        }
        // Report-only categories (issue #8) never delete, even with --apply.
        // They inherit every other guard (symlink, protected, scope, git,
        // age) but are forced unsafe with a report-only reason that tells
        // the user the manual command they could run. No deletion path
        // exists; clean --apply with these categories present is a no-op for
        // them (they stay safe:false, reclaimable zero).
        if category.isReportOnly {
            let base = category.displayReason
            // Still enforce symlink/protected/scope/git/age guards so the
            // reason reflects the real failure when one applies; otherwise
            // fall through to the report-only message. Check each guard
            // explicitly so the reason is precise and fail-closed.
            if ScourPaths.isSymlink(p) {
                return (false, "report-only (\(base)): symlink candidate is never followed")
            }
            if p == "/" || p == home || roots.contains(p) {
                return (false, "report-only (\(base)): top-level directory can never be deleted")
            }
            for prot in protectedPaths {
                if ScourPaths.isInside(child: p, parent: prot) {
                    return (false, "report-only (\(base)): protected by config rule \(prot)")
                }
                if ScourPaths.isInside(child: prot, parent: p) {
                    return (false, "report-only (\(base)): contains protected path \(prot)")
                }
            }
            let insideRoots = roots.contains { ScourPaths.isInside(child: p, parent: $0) }
            if !insideRoots {
                if !includeGlobal {
                    return (false, "report-only (\(base)): outside named root(s); pass --include-global-caches to include global scope")
                }
                let insideKnownGlobal = knownBases().contains { ScourPaths.isInside(child: p, parent: $0) }
                    || category == .gitWorktree
                    || category == .scratchClone
                    || category == .iosBackup
                    || category == .timeMachineSnapshot
                if !insideKnownGlobal {
                    return (false, "report-only (\(base)): outside named roots and known global locations")
                }
            }
            // Report-only categories are never repo-deleting, so they get
            // the narrow path-scoped guard, not the full repo-wide one.
            if let refusal = trackedRefusalReason(path: p, category: category, recheck: recheck) {
                return (false, "report-only (\(base)): \(refusal)")
            }
            if ageDays < 0 {
                return (false, "report-only (\(base)): age unknown (no trustworthy newest modification time); failing closed")
            }
            if ageDays < ageThreshold {
                return (false, "report-only (\(base)): too recent: newest file is \(ageDays)d old, threshold is \(ageThreshold)d — \(base)")
            }
            // All guards passed, but report-only still never safe.
            switch category {
            case .iosBackup:
                return (false, "report-only (\(base)): iOS backups are never auto-deleted; to remove, delete in Finder or run `rm -rf \"\(p)\"` (not executed by scour)")
            case .timeMachineSnapshot:
                return (false, "report-only (\(base)): Time Machine snapshots are never thinned by scour; to thin, run `sudo tmutil thinlocalsnapshots / 1000000000 4` or `sudo tmutil deletelocalsnapshots <snapshot_date>` (not executed by scour; requires privilege, so scour only reports)")
            default:
                return (false, "report-only (\(base)): never auto-deleted")
            }
        }
        // Git-tracked-path guard (Dec 20 incident): a candidate that is
        // git-tracked or contains tracked files in its containing repo (or a
        // parent repo's index, e.g. a gitlink) is never disposable, across
        // ALL destructive categories. Centralized here so every category
        // inherits it; re-queried fresh at deletion time (`recheck: true`).
        if let refusal = trackedRefusalReason(path: p, category: category, recheck: recheck) {
            return (false, refusal)
        }
        // Browser caches (issue #5): only the explicitly enumerated cache
        // directories; a running browser is fail-closed (cache not touched,
        // skip that browser entirely). Re-checked at deletion time too.
        if category == .browserCache {
            guard let loc = BrowserCaches.find(path: p, home: home) else {
                return (false, "browser cache path is not one of the explicitly enumerated browser cache directories")
            }
            if BrowserCaches.isRunning(browser: loc.browser, bundleID: loc.bundleID, runningApps: runningApps) {
                return (false, "browser \(loc.browser) is running; cache not touched")
            }
        }
        // Trash (issue #5): direct children of ~/.Trash only; the Trash
        // directory itself is never a candidate. Emptying requires an
        // explicit age rule (--older-than N with N > 0); never blind-empty.
        if category == .trash {
            let base = TrashInstallerRules.trashBase(home: home)
            if p == ScourPaths.normalize(base) || !TrashInstallerRules.isDirectChild(path: p, of: base) {
                return (false, "trash item is not a direct child of ~/.Trash (the Trash directory itself is never deleted)")
            }
            if ageDays >= 0, ageThreshold <= 0 {
                return (false, "trash item: no age rule given; pass --older-than <days> (>0) to empty only items older than that threshold (never blind-empty)")
            }
            if ageDays >= 0, ageDays < ageThreshold {
                return (false, "does not match trash rule: item is \(ageDays)d old, threshold is \(ageThreshold)d — left untouched")
            }
        }
        // Installer leftovers (issue #5): only .dmg/.pkg/.iso directly in
        // ~/Downloads or ~/Desktop; file age + type only.
        if category == .installer {
            let direct = TrashInstallerRules.installerBases(home: home).contains {
                TrashInstallerRules.isDirectChild(path: p, of: $0)
            }
            if !direct {
                return (false, "installer is not a direct child of ~/Downloads or ~/Desktop")
            }
            if TrashInstallerRules.installerExtension(path: p) == nil {
                return (false, "not an installer file type (.dmg/.pkg/.iso)")
            }
        }
        // Orphan app leftovers (issue #6): NOT an uninstaller. Only direct
        // children of the five enumerated user Library locations whose
        // owning bundle id is provably absent from /Applications and
        // ~/Applications. Ambiguous/app-name-only/system/installed/running/
        // incomplete-inventory cases fail closed. Re-evaluated fresh at
        // deletion time because each apply uses a new SafetyEvaluator.
        if category == .orphanLeftover {
            let inv: OrphanInventory
            if let cached = orphanInventoryCache {
                inv = cached
            } else {
                inv = OrphanLeftovers.buildInventory(home: home)
                orphanInventoryCache = inv
            }
            let verdict = OrphanLeftovers.evaluate(path: p, home: home, inventory: inv)
            if !verdict.deletable {
                return (false, verdict.reason)
            }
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
                || category == .trash
                || category == .installer
                || (category == .orphanLeftover && OrphanLeftovers.isDirectChild(path: p, home: home))
            if !insideKnownGlobal {
                return (false, "outside named roots and known global locations")
            }
        }
        // Full repo-wide git guard (dirty incl. untracked, stash, unpushed,
        // no-remote) applies ONLY to categories that delete a whole
        // checkout. Regenerable in-repo artifacts already passed the narrow
        // path-scoped guard above (`trackedRefusalReason`): deleting
        // gitignored build output cannot lose work, so a dirty or unpushed
        // enclosing repo must not block it.
        if category.isRepoDeleting, let repo = GitGuard.enclosingRepo(for: p, home: home) {
            let verdict: GitGuard.Verdict
            if !recheck, let cached = gitCache[repo] {
                verdict = cached
            } else {
                verdict = GitGuard.evaluate(repo: repo, git: git)
                if !recheck { gitCache[repo] = verdict }
            }
            if !verdict.ok { return (false, verdict.reason) }
        }
        // v1.1 category-specific guards (all fail-closed, all absolute:
        // no flag overrides them). Simulator recency uses the stricter
        // of the effective threshold and the configured floor, so an
        // explicit `--older-than 0` can never make a recent device safe.
        let base = ScourPaths.basename(of: p)
        switch category {
        case .simulator, .xctestDevice:
            guard let oracle = simOracle else {
                return (false, "simulator state checker unavailable; failing closed")
            }
            let floor = category == .simulator ? simulatorFloorDays : xctestFloorDays
            if let refusal = oracle.refusal(udid: base, path: p, thresholdDays: max(ageThreshold, floor)) {
                return refusal
            }
        case .deviceSupport:
            guard let version = DeviceSupportVersion.parse(base) else {
                return (false, "unparseable DeviceSupport version in '\(base)'; failing closed")
            }
            guard let newest = deviceSupportNewestVersion else {
                return (false, "could not determine newest DeviceSupport version; failing closed")
            }
            if DeviceSupportVersion.compare(version, newest) == 0 {
                return (false, "newest DeviceSupport version (\(base)) is presumed current and is never deleted")
            }
        case .libraryCaches:
            guard let provider = runningApps else {
                return (false, "running-app check unavailable for \(base); failing closed")
            }
            let check = provider.check(appName: base)
            if !check.known {
                return (false, "running-app check failed for \(base); failing closed")
            }
            if check.running {
                return (false, "app appears to be running (\(base)); its cache is refused")
            }
        case .derivedData, .xcresult, .swiftBuild, .rustTarget, .nodeModules, .nextBuild,
             .gitWorktree, .scratchClone, .homebrewCache, .cargoCache, .npmCache, .pnpmStore,
             .pythonCache, .gradleCache, .mavenCache, .bunCache, .libraryLogs,
             .iosBackup, .timeMachineSnapshot,
             .browserCache, .trash, .installer, .orphanLeftover:
            break
        }
        if ageDays < ageThreshold {
            if category == .installer {
                return (false, "does not match installer rule: file is \(ageDays)d old, threshold is \(ageThreshold)d — left untouched")
            }
            return (false, "too recent: newest file is \(ageDays)d old, threshold is \(ageThreshold)d")
        }
        return (true, category.displayReason)
    }
}
