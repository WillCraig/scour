import Darwin
import Foundation

let scourVersion = "0.1.0"

let helpText = """
scour — fast, safe cleanup of macOS developer disk junk

USAGE:
    scour scan [--json] [--progress] [--category <list>] [--older-than <days>] [--root <dir>]... [<root>...] [--include-global-caches] [--config <path>]
  scour clean [--json] [--apply] [--permanent] [--progress] [--selection-file <path>] [--path <path>]... [--category <list>] [--older-than <days>] [--root <dir>]... [<root>...] [--include-global-caches] [--config <path>]
  scour analyze [--json] [--top <n>] [--depth <n>] [--config <path>] [<path>]
  scour doctor [--json] [--config <path>]
  scour optimize <task> [--json] [--apply] [--config <path>]
  scour status [--json] [--config <path>]

COMMANDS:
  scan     Find reclaimable items and report sizes. Never modifies anything.
  clean    Like scan, then move safe items to Trash only if --apply is given
           (dry run by default; --permanent hard-deletes instead).
  analyze  Read-only largest-paths tree over a target path (never modifies anything).
  doctor   Check config, git, Full Disk Access, disk space, and known locations.
  optimize Named, one-at-a-time maintenance tasks (dry run by default; see `scour optimize`).
  status   Read-only system/disk pressure readout (volumes, memory, CPU, battery,
           thermal, top scan-engine pressure sources). Never modifies anything.

FLAGS:
  --json                  Emit schema_version 1 JSON on stdout.
  --category <list>       Comma-separated category ids (default: all enabled).
  --older-than <days>     Only consider items whose newest file is at least <days> old (0 = no filter).
  --root <dir>            Root to scan for project-local artifacts (repeatable; default from config).
  <root>                  Positional root(s), equivalent to --root (e.g. `scour scan ~/Developer`).
  --include-global-caches Also scan known cache/DerivedData locations and worktrees
                          outside the named roots (global scope). Without it, --root
                          confines the scan and --apply never deletes outside the roots.
                          The pnpm store stays prune-only either way (`pnpm store prune`).
  --fresh-build-days <n>  DerivedData/target/.build younger than <n> days are not safe
                          by default (default from config, else 1).
  --top <n>               analyze only: max children per level, largest first (1-100, default 10).
  --depth <n>             analyze only: max tree depth (0-10, default 3).
  --apply                 clean only: actually remove items. Without it, clean is a dry run.
  --permanent             clean only: hard-delete instead of moving items to Trash.
                          Without it, --apply moves items to Trash (recoverable; bytes
                          are NOT freed until Trash is emptied, reported as trashed).
                          git-worktree items always use `git worktree remove` and
                          simulator items `simctl delete`: Trash cannot represent
                          their tool-managed registration, so they are never trashed.
                          Items already in Trash (category trash) are always
                          permanently removed, since trashing them again frees nothing.
  --progress              scan/clean: NDJSON progress events on stderr (stdout unchanged).
  --selection-file <path> clean only: JSON selection {"schema_version":1,"paths":[...],"categories":[...]}.
  --path <path>           clean only: one explicitly selected path (repeatable).
  --config <path>         Config file (default ~/.config/scour/config.toml).
  --version               Print version.
  --help                  Print this help.

SAFETY: dry-run by default; --apply trashes by default (recoverable, not
freed) unless --permanent is given; discovery is confined to the named roots unless
--include-global-caches is given; protected paths, dirty/unpushed git state,
git-tracked paths, symlinks, and unknown-age items are never deleted. Analyze is read-only and
confined to its target path: it never follows symlinks or crosses mounts.
v1.1 categories (simulator, xctest-device, device-support, gradle-cache,
maven-cache, bun-cache, library-caches, library-logs) are opt-in only:
explicit --category plus --include-global-caches, Shutdown/recency checks
for simulators, running-app refusal for Library caches.
See docs/SPEC.md.
"""

struct Options {
    var command: String = ""
    var json = false
    var apply = false
    var permanent = false
    var progress = false
    var selectionFile: String? = nil
    var selectionPaths: [String] = []
    var includeGlobalCaches = false
    var freshBuildDays: Int? = nil
    var categoriesArg: [String] = []
    var hasCategoryArg = false
    var olderThan: Int? = nil
    var rootsArg: [String] = []
    var configPath: String? = nil
    var analyzeTargets: [String] = []
    var top: Int? = nil
    var maxDepth: Int? = nil
    var optimizeTask: String? = nil
}

func failUsage(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("scour: \(message)\n").utf8))
    exit(2)
}

func parseArgs(_ args: [String]) -> Options {
    var opts = Options()
    var i = 0
    var sawCommand = false
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "--version":
            print("scour \(scourVersion)")
            exit(0)
        case "--help", "-h", "help":
            print(helpText)
            exit(0)
        case "scan", "clean", "doctor", "analyze", "optimize", "status":
            if sawCommand { failUsage("multiple commands given") }
            sawCommand = true
            opts.command = arg
        case "--json":
            opts.json = true
        case "--apply":
            opts.apply = true
        case "--permanent":
            opts.permanent = true
        case "--progress":
            opts.progress = true
        case "--selection-file":
            i += 1
            guard i < args.count else { failUsage("--selection-file requires a value") }
            opts.selectionFile = args[i]
        case "--path":
            i += 1
            guard i < args.count else { failUsage("--path requires a value") }
            opts.selectionPaths.append(args[i])
        case "--include-global-caches":
            opts.includeGlobalCaches = true
        case "--fresh-build-days":
            i += 1
            guard i < args.count, let v = Int(args[i]), v >= 0 else {
                failUsage("--fresh-build-days requires a non-negative integer")
            }
            opts.freshBuildDays = v
        case "--top":
            i += 1
            guard i < args.count, let v = Int(args[i]) else {
                failUsage("--top requires an integer")
            }
            opts.top = v
        case "--depth":
            i += 1
            guard i < args.count, let v = Int(args[i]) else {
                failUsage("--depth requires an integer")
            }
            opts.maxDepth = v
        case "--category":
            i += 1
            guard i < args.count else { failUsage("--category requires a value") }
            opts.hasCategoryArg = true
            opts.categoriesArg.append(contentsOf: args[i].split(separator: ",").map(String.init))
        case "--older-than":
            i += 1
            guard i < args.count, let v = Int(args[i]), v >= 0 else {
                failUsage("--older-than requires a non-negative integer")
            }
            opts.olderThan = v
        case "--root":
            i += 1
            guard i < args.count else { failUsage("--root requires a value") }
            opts.rootsArg.append(args[i])
        case "--config":
            i += 1
            guard i < args.count else { failUsage("--config requires a value") }
            opts.configPath = args[i]
        default:
            if arg.hasPrefix("--category=") {
                opts.hasCategoryArg = true
                opts.categoriesArg.append(contentsOf: arg.dropFirst("--category=".count).split(separator: ",").map(String.init))
            } else if arg.hasPrefix("--older-than=") {
                guard let v = Int(arg.dropFirst("--older-than=".count)), v >= 0 else { failUsage("--older-than requires a non-negative integer") }
                opts.olderThan = v
            } else if arg.hasPrefix("--root=") {
                opts.rootsArg.append(String(arg.dropFirst("--root=".count)))
            } else if arg.hasPrefix("--fresh-build-days=") {
                guard let v = Int(arg.dropFirst("--fresh-build-days=".count)), v >= 0 else { failUsage("--fresh-build-days requires a non-negative integer") }
                opts.freshBuildDays = v
            } else if arg.hasPrefix("--config=") {
                opts.configPath = String(arg.dropFirst("--config=".count))
            } else if arg.hasPrefix("--selection-file=") {
                opts.selectionFile = String(arg.dropFirst("--selection-file=".count))
            } else if arg.hasPrefix("--path=") {
                opts.selectionPaths.append(String(arg.dropFirst("--path=".count)))
            } else if arg.hasPrefix("--top=") {
                guard let v = Int(arg.dropFirst("--top=".count)) else { failUsage("--top requires an integer") }
                opts.top = v
            } else if arg.hasPrefix("--depth=") {
                guard let v = Int(arg.dropFirst("--depth=".count)) else { failUsage("--depth requires an integer") }
                opts.maxDepth = v
            } else if arg.hasPrefix("-") {
                failUsage("unknown flag '\(arg)'")
            } else if sawCommand, opts.command == "analyze" {
                opts.analyzeTargets.append(arg)
            } else if sawCommand, opts.command == "scan" || opts.command == "clean" {
                // Positional root(s): `scour scan ~/Developer` == `--root ~/Developer`.
                opts.rootsArg.append(arg)
            } else if sawCommand, opts.command == "optimize" {
                if opts.optimizeTask != nil {
                    failUsage("optimize runs exactly one task at a time; there is no 'optimize all'")
                }
                opts.optimizeTask = arg
            } else {
                failUsage("unknown command '\(arg)'")
            }
        }
        i += 1
    }
    if !sawCommand {
        print(helpText)
        exit(0)
    }
    if opts.apply && opts.command != "clean" && opts.command != "optimize" {
        failUsage("--apply is only valid for clean/optimize")
    }
    if opts.permanent && opts.command != "clean" {
        failUsage("--permanent is only valid for clean")
    }
    let hasSelection = opts.selectionFile != nil || !opts.selectionPaths.isEmpty
    if opts.command == "doctor", opts.includeGlobalCaches || opts.freshBuildDays != nil {
        failUsage("--include-global-caches/--fresh-build-days are only valid for scan/clean")
    }
    if opts.command == "doctor", opts.progress || hasSelection {
        failUsage("--progress/--selection-file/--path are only valid for scan/clean")
    }
    if opts.command == "scan", hasSelection {
        failUsage("--selection-file/--path are only valid for clean")
    }
    if opts.command != "analyze", opts.top != nil || opts.maxDepth != nil {
        failUsage("--top/--depth are only valid for analyze")
    }
    if opts.command == "analyze" {
        if opts.hasCategoryArg || opts.olderThan != nil || opts.includeGlobalCaches || opts.freshBuildDays != nil || opts.progress || hasSelection {
            failUsage("--category/--older-than/--include-global-caches/--fresh-build-days/--progress/--selection-file/--path are only valid for scan/clean")
        }
        if let top = opts.top, !(1...100).contains(top) {
            failUsage("--top must be between 1 and 100")
        }
        if let depth = opts.maxDepth, !(0...10).contains(depth) {
            failUsage("--depth must be between 0 and 10")
        }
        if opts.analyzeTargets.count + (opts.analyzeTargets.isEmpty ? opts.rootsArg.count : 0) > 1 {
            failUsage("analyze takes at most one target path")
        }
        if !opts.analyzeTargets.isEmpty && !opts.rootsArg.isEmpty {
            failUsage("analyze takes at most one target path")
        }
    }
    if opts.command == "status" {
        if opts.includeGlobalCaches || opts.freshBuildDays != nil || opts.hasCategoryArg || opts.olderThan != nil || !opts.rootsArg.isEmpty {
            failUsage("--category/--older-than/--root/--include-global-caches/--fresh-build-days are only valid for scan/clean")
        }
        if opts.progress || hasSelection {
            failUsage("--progress/--selection-file/--path are only valid for scan/clean")
        }
    }
    // Validate categories against the known set (including Phase 1.5 simulator).
    for raw in opts.categoriesArg {
        if Category(rawValue: raw) == nil {
            failUsage("unknown category '\(raw)'")
        }
    }
    if opts.command == "optimize" {
        if opts.hasCategoryArg || opts.olderThan != nil || !opts.rootsArg.isEmpty
            || opts.includeGlobalCaches || opts.freshBuildDays != nil
            || opts.progress || hasSelection {
            failUsage("scan/clean flags are not valid for optimize; use --json, --apply, and --config")
        }
        guard let taskName = opts.optimizeTask else {
            print(optimizeHelpText)
            exit(0)
        }
        guard OptimizeTask(rawValue: taskName) != nil else {
            let excludedNote = (taskName == "rebuild-spotlight" || taskName == "purge-memory")
                ? " (Spotlight rebuild and memory purge are deliberately excluded from scour)"
                : ""
            failUsage("unknown optimize task '\(taskName)'\(excludedNote)")
        }
    }
    return opts
}

func ageThreshold(for category: Category, explicit: Int?, config: ScourConfig, freshBuildDays: Int) -> Int {
    if let explicit { return explicit }
    switch category {
    case .gitWorktree: return config.gitWorktreeDays
    case .scratchClone: return config.scratchCloneDays
    // Fresh-build guard (#11): artifacts built today (e.g. an actively
    // building Xcode project) are not safe by default. Configurable via
    // [age] fresh_build_days / --fresh-build-days; explicit --older-than
    // overrides this like every other default.
    case .derivedData, .swiftBuild, .rustTarget:
        return freshBuildDays
    case .simulator:
        return config.simulatorDays
    case .xctestDevice:
        return config.xctestDeviceDays
    case .deviceSupport:
        return config.deviceSupportDays
    case .libraryCaches:
        return config.libraryCachesDays
    case .libraryLogs:
        return config.libraryLogsDays
    case .installer:
        return TrashInstallerRules.installerDefaultDays
    case .trash:
        return 0 // no default rule: explicit --older-than N (>0) required
    case .xcresult, .nodeModules, .nextBuild,
         .homebrewCache, .cargoCache, .npmCache, .pnpmStore, .pythonCache,
         .gradleCache, .mavenCache, .bunCache, .browserCache,
         .iosBackup, .timeMachineSnapshot, .orphanLeftover:
        return 0
    }
}

func byteOrderLess(_ a: String, _ b: String) -> Bool {
    Array(a.utf8).lexicographicallyPrecedes(Array(b.utf8))
}

/// For each path, the index of its nearest containing path in the same list
/// (lexical ancestry after the same normalization `ScourPaths.isInside`
/// uses), or nil when no other path contains it. Walks normalized parent
/// components once per path: O(n * depth) instead of the previous pairwise
/// O(n^2) `isInside` scan (which dominated large scans with thousands of
/// global candidates such as orphan-leftover entries).
func nearestContainingIndices(for paths: [String]) -> [Int?] {
    let normalized = paths.map { ScourPaths.normalize($0) }
    var indexByNormalized: [String: Int] = [:]
    for (idx, p) in normalized.enumerated() where indexByNormalized[p] == nil {
        indexByNormalized[p] = idx
    }
    var result = [Int?](repeating: nil, count: paths.count)
    for idx in paths.indices {
        let child = normalized[idx]
        if child == "/" { continue }
        var cursor = child
        while cursor != "/" {
            guard let slash = cursor.lastIndex(of: "/"), slash != cursor.startIndex else { break }
            let parent = String(cursor[..<slash])
            if let ancestorIdx = indexByNormalized[parent], ancestorIdx != idx {
                result[idx] = ancestorIdx
                break
            }
            cursor = parent
        }
        if result[idx] == nil, let rootIdx = indexByNormalized["/"], rootIdx != idx {
            result[idx] = rootIdx
        }
    }
    return result
}

func collectItems(
    opts: Options, config: ScourConfig, roots: [String], enabled: [Category],
    includeGlobal: Bool, freshBuildDays: Int,
    git: String?, errors: inout [ScourErrorEntry], excluded: inout [ExcludedPath], reporter: ProgressReporter,
    deadline: Date? = nil, deadlineState: DeadlineState? = nil
) -> [Item] {
    let home = ScourPaths.home()
    var discovery = Discovery()
    discovery.home = home
    let excludedCollector = ExcludedCollector()
    let enabledSet = Set(enabled)
    reporter.phaseProgress("discover", currentPath: roots.first)
    for root in roots {
        // Coarse heartbeat: the root being scanned, never deep paths.
        discovery.onDirectory = { _ in reporter.noteDiscovery(currentPath: root) }
        discovery.scanRoot(root, enabled: enabledSet)
    }
    discovery.onDirectory = nil
    // Known locations (DerivedData + caches hang off HOME, not the roots)
    // are global scope: discovered only with the explicit opt-in, so that
    // --root confines the scan (#11). A named root covering $HOME makes
    // them root scope instead; discovery then happens via the opt-in-free
    // path below because includeGlobal is implied by coverage.
    let rootCoversHome = roots.contains { ScourPaths.isInside(child: home, parent: $0) }
    let globalDiscovery = includeGlobal || rootCoversHome
    if globalDiscovery {
        discovery.scanKnownChildren(base: home + "/Library/Developer/Xcode/DerivedData", category: .derivedData, enabled: enabledSet)
        discovery.scanKnownItem(path: home + "/Library/Caches/Homebrew", category: .homebrewCache, enabled: enabledSet)
        discovery.scanKnownItem(path: home + "/.cargo/registry/cache", category: .cargoCache, enabled: enabledSet)
        discovery.scanKnownItem(path: home + "/.cargo/git/checkouts", category: .cargoCache, enabled: enabledSet)
        discovery.scanKnownItem(path: home + "/.npm/_cacache", category: .npmCache, enabled: enabledSet)
        discovery.scanKnownItem(path: home + "/Library/pnpm/store", category: .pnpmStore, enabled: enabledSet)
        discovery.scanKnownItem(path: home + "/.cache/uv", category: .pythonCache, enabled: enabledSet)
        discovery.scanKnownItem(path: home + "/Library/Caches/pip", category: .pythonCache, enabled: enabledSet)
        // Report-only categories (issue #8) — global scope, inherit confinement.
        discovery.scanIOSBackups(home: home, enabled: enabledSet, roots: roots, includeGlobal: globalDiscovery)
        discovery.scanTMSnapshots(enabled: enabledSet, roots: roots, includeGlobal: globalDiscovery)
        // v1.1 opt-in categories (#4): each scan no-ops unless its
        // category was explicitly requested, and this whole block only
        // runs under the global opt-in (or a root covering $HOME).
        discovery.scanDeviceChildren(base: home + "/Library/Developer/CoreSimulator/Devices", category: .simulator, enabled: enabledSet)
        discovery.scanXCTestDevices(home: home, enabled: enabledSet)
        discovery.scanDeviceSupport(home: home, enabled: enabledSet)
        discovery.scanKnownItem(path: home + "/.gradle/caches", category: .gradleCache, enabled: enabledSet)
        discovery.scanKnownItem(path: home + "/.m2/repository", category: .mavenCache, enabled: enabledSet)
        discovery.scanKnownItem(path: home + "/.bun/install/cache", category: .bunCache, enabled: enabledSet)
        // Homebrew/pip stay owned by their dedicated categories above.
        discovery.scanLibraryChildren(base: home + "/Library/Caches", category: .libraryCaches, enabled: enabledSet, exclude: ["Homebrew", "pip"])
        discovery.scanLibraryChildren(base: home + "/Library/Logs", category: .libraryLogs, enabled: enabledSet, exclude: [], includeRegularFiles: true)
        // Issue #5: browser caches, Trash entries, installer leftovers.
        discovery.scanBrowserCaches(home: home, enabled: enabledSet)
        discovery.scanTrash(home: home, enabled: enabledSet)
        discovery.scanInstallers(home: home, enabled: enabledSet)
    } else {
        // Even without global opt-in, report-only categories obey the same
        // confinement helper (they check includeGlobal internally), so call
        // them unconditionally — they will no-op when out-of-scope.
        discovery.scanIOSBackups(home: home, enabled: enabledSet, roots: roots, includeGlobal: globalDiscovery)
        discovery.scanTMSnapshots(enabled: enabledSet, roots: roots, includeGlobal: globalDiscovery)
    }
    // Orphan app leftovers (issue #6): enumerated user Library locations,
    // global scope (requires --include-global-caches unless a root covers).
    // Called after known-cache discovery so a path already claimed by a
    // specific cache category keeps that category.
    discovery.scanOrphanLeftovers(home: home, enabled: enabledSet, roots: roots, includeGlobal: globalDiscovery)
    discovery.scanScratch(dirs: config.scratchDirs, enabled: enabledSet, roots: roots, includeGlobal: globalDiscovery)
    discovery.scanWorktrees(git: git, enabled: enabledSet, roots: roots, includeGlobal: globalDiscovery)
    for e in discovery.errors {
        reporter.errorEvent(path: e.path, message: e.message, phase: "discover")
    }
    errors.append(contentsOf: discovery.errors)
    excludedCollector.add(discovery.excluded)
    reporter.setTotalCandidates(discovery.candidates.count)
    // Candidate-level containment (path ancestry among all candidates),
    // used only to keep the progress `bytes_found` counter equal to the
    // final non-contained total. Final JSON containment is recomputed
    // by markContained over the surviving items below.
    var containedCandidatePaths = Set<String>()
    let candidateContainers = nearestContainingIndices(for: discovery.candidates.map(\.path))
    for (idx, cand) in discovery.candidates.enumerated() where candidateContainers[idx] != nil {
        containedCandidatePaths.insert(cand.path)
    }
    reporter.phaseProgress("git-check", currentPath: roots.first)

    // Oracles load lazily on first use: default scans (no v1.1
    // categories enabled) never spawn simctl/ps at all.
    let simOracle = SimctlOracle()
    let evaluator = SafetyEvaluator(
        home: home, roots: roots, protectedPaths: config.protectedPaths,
        scratchDirs: config.scratchDirs, includeGlobal: globalDiscovery, git: git,
        simOracle: simOracle, runningApps: RunningAppsProvider(),
        deviceSupportNewestVersion: DeviceSupportVersion.newest(home: home),
        simulatorFloorDays: config.simulatorDays, xctestFloorDays: config.xctestDeviceDays
    )
    // Full repo-wide git verdicts are only needed for repo-deleting
    // categories; other candidates use the path-scoped checks prewarmed
    // from the candidate list below.
    let candidateRepos = discovery.candidates.filter { $0.category.isRepoDeleting }.compactMap {
        GitGuard.enclosingRepo(for: $0.path, home: home)
    }
    evaluator.prewarm(repos: candidateRepos, candidates: discovery.candidates.map { ($0.path, $0.category) })
    let now = Int64(Date().timeIntervalSince1970)
    var items: [Item] = []
    for cand in discovery.candidates {
        // Optional bounded scan for `scour status`: stop sizing candidates
        // once the budget is spent, still returning a valid partial list.
        if let deadline, Date() >= deadline {
            deadlineState?.hit = true
            break
        }
        // Top-level dirs can never be items.
        if cand.path == "/" || cand.path == home || roots.contains(cand.path) {
            reporter.noteScanned(currentPath: ScourPaths.parent(of: cand.path))
            continue
        }
        // Time Machine snapshots are synthetic paths (report-only, issue #8) — never walk the filesystem.
        // Their age/size are derived from the snapshot name via tmutil, not mtime.
        if cand.category == .timeMachineSnapshot {
            let snapName = cand.path.split(separator: "/").last.map(String.init) ?? cand.path
            let (parsedDate, dateKnown, rfc) = TMSnapshotScanner.parseDate(from: String(snapName))
            let ageDays: Int
            if let d = parsedDate {
                let sec = Double(now) - d.timeIntervalSince1970
                ageDays = sec < 0 ? 0 : Int(sec / 86400)
            } else {
                ageDays = -1
            }
            if let explicit = opts.olderThan, explicit > 0, ageDays < 0 || ageDays < explicit {
                reporter.noteScanned(currentPath: ScourPaths.parent(of: cand.path))
                continue
            }
            let threshold = ageThreshold(for: cand.category, explicit: opts.olderThan, config: config, freshBuildDays: freshBuildDays)
            let (safe, reason) = evaluator.evaluate(
                path: cand.path, category: cand.category, ageDays: ageDays,
                ageThreshold: threshold, recheck: false
            )
            // tmutil does not attribute per-snapshot sizes faithfully — report unknown, not estimated.
            let insideRoots = roots.contains { ScourPaths.isInside(child: cand.path, parent: $0) }
            var item = Item(
                path: cand.path, category: cand.category, bytes: 0,
                fileCount: 0, ageDays: ageDays, safe: safe, reason: reason,
                deleted: nil, isSymlink: false
            )
            item.scope = insideRoots ? "root" : "global"
            item.reportOnly = true
            item.snapshotName = String(snapName)
            item.snapshotDate = rfc
            item.snapshotDateKnown = dateKnown
            item.snapshotSizeKnown = false
            // Bytes remain 0 and sizeKnown false: unknown, never estimated (spec best-effort).
            // Enrich reason with snapshot date/size info while keeping report-only prefix from evaluator.
            if dateKnown, let rfc { item.reason += " — snapshot date \(rfc), size unknown (tmutil does not attribute size per snapshot; report `unknown` rather than estimating)" }
            else { item.reason += " — snapshot date unknown, size unknown" }
            items.append(item)
            reporter.noteScanned(countedBytes: 0, currentPath: ScourPaths.parent(of: cand.path))
            continue
        }
        let stats: WalkStats
        if cand.isSymlink {
            var s = WalkStats()
            if let st = ScourPaths.lstat(cand.path) {
                s.bytes = UInt64(st.st_blocks) * 512
                s.newestMtime = Int64(st.st_mtimespec.tv_sec)
            }
            stats = s
        } else {
            let coarse = ScourPaths.parent(of: cand.path)
            if reporter.enabled {
                stats = WalkerBridge.walk(path: cand.path, progress: { bytes, files in
                    reporter.walkerProgress(coarsePath: coarse, currentBytes: bytes, currentFiles: files)
                })
            } else {
                stats = WalkerBridge.walk(path: cand.path)
            }
            for e in stats.errors {
                errors.append(ScourErrorEntry(path: e, message: "unreadable during walk"))
                reporter.errorEvent(path: e, message: "unreadable during walk", phase: "size")
            }
            excludedCollector.add(stats.excluded)
        }
        // Zero/missing newest mtime => age unknown (-1), fail-closed. It
        // must never be reported as a huge age that passes age gates.
        let ageDays = stats.newestMtime <= 0
            ? -1
            : max(0, Int((now - stats.newestMtime) / 86400))
        // An explicit --older-than N (N > 0) filters items out entirely,
        // including unknown-age items (they cannot prove they are old
        // enough). --older-than 0 means no filter: unknown-age items stay
        // listed, marked unsafe. Category defaults (git/scratch/fresh)
        // keep too-recent items listed as unsafe.
        // Trash and installer rules keep non-matching items listed as
        // skipped instead of filtering them out (issue #5 spec: items not
        // matching the rule are left untouched and reported as skipped).
        if cand.category != .trash, cand.category != .installer,
           let explicit = opts.olderThan, explicit > 0, ageDays < 0 || ageDays < explicit {
            reporter.noteScanned(currentPath: ScourPaths.parent(of: cand.path))
            continue
        }
        let threshold = ageThreshold(for: cand.category, explicit: opts.olderThan, config: config, freshBuildDays: freshBuildDays)
        let (safe, reason) = evaluator.evaluate(
            path: cand.path, category: cand.category, ageDays: ageDays,
            ageThreshold: threshold, recheck: false
        )
        let insideRoots = roots.contains { ScourPaths.isInside(child: cand.path, parent: $0) }
        var item = Item(
            path: cand.path, category: cand.category, bytes: stats.bytes,
            fileCount: stats.fileCount, ageDays: ageDays, safe: safe, reason: reason,
            deleted: nil, isSymlink: cand.isSymlink
        )
        item.scope = insideRoots ? "root" : "global"
        item.pruneOnly = cand.category == .pnpmStore
        item.reportOnly = cand.category.isReportOnly
        // iOS backup metadata: fail-soft per-item, never guess (issue #8).
        if cand.category == .iosBackup {
            let meta: (String?, Bool, String?, Bool, String?)
            if cand.isSymlink {
                // Symlink candidate: never follow it or read through it.
                meta = (nil, false, nil, false, "symlink backup; metadata not read")
            } else {
                meta = IOSBackupScanner.parseInfoPlist(backupPath: cand.path)
            }
            let dn = meta.0, dnKnown = meta.1, bd = meta.2, bdKnown = meta.3
            item.deviceName = dn
            item.deviceNameKnown = dnKnown
            item.backupDate = bd
            item.backupDateKnown = bdKnown
            // Enrich reason with device/date/size context while preserving the report-only prefix.
            // Never mutate the safety reason to guess missing fields.
            var enrichment = " — iOS backup"
            if dnKnown, let dn { enrichment += " device \"\(dn)\"" } else { enrichment += " device unknown" }
            if bdKnown, let bd { enrichment += ", date \(bd)" } else { enrichment += ", date unknown" }
            enrichment += ", size \(stats.bytes) bytes (\(stats.fileCount) files)"
            enrichment += " — report-only; never auto-deleted"
            item.reason += enrichment
            // Fail-soft: incomplete metadata is flagged via device_name_known/backup_date_known
            // and reason enrichment, not via errors[] (which would make the whole scan exit 1).
            // The item remains present with null fields for unknown values — never guessed.
        }
        if cand.category == .simulator || cand.category == .xctestDevice {
            item.simulatorEvidence = simOracle.evidence(
                udid: ScourPaths.basename(of: cand.path), path: cand.path)
        }
        if cand.category == .browserCache, let loc = BrowserCaches.find(path: cand.path, home: home) {
            item.browser = loc.browser
            item.browserRunning = BrowserCaches.isRunning(
                browser: loc.browser, bundleID: loc.bundleID, runningApps: evaluator.runningApps
            )
        }
        if cand.category == .installer {
            item.installerType = TrashInstallerRules.installerExtension(path: cand.path)
        }
        if cand.category == .orphanLeftover, let inf = OrphanLeftovers.inference(path: cand.path, home: home) {
            item.ownerAppName = inf.appName
            item.ownerBundleID = inf.bundleID
            item.matchBasis = inf.kind == .bundleID ? "bundle-id" : "app-name"
        }
        items.append(item)
        // Contained candidates are walked but excluded from bytes_found
        // (their bytes are already counted in their ancestor's).
        reporter.noteScanned(
            countedBytes: containedCandidatePaths.contains(cand.path) ? 0 : stats.bytes,
            currentPath: ScourPaths.parent(of: cand.path)
        )
    }
    reporter.phaseProgress("size", currentPath: roots.first)
    items.sort { byteOrderLess($0.path, $1.path) }
    markContained(&items)
    excluded = excludedCollector.all
    return items
}

/// Mark each item that lives inside another candidate (e.g. a scratch
/// clone's `.build`, a worktree's `.xcresult`) as contained in its nearest
/// candidate ancestor. Contained items are excluded from summary byte
/// totals (no double-counting), and containment then decides the
/// *effective* verdict (see `applyContainmentSafety`).
func markContained(_ items: inout [Item]) {
    let nearest = nearestContainingIndices(for: items.map(\.path))
    for i in items.indices {
        items[i].containedBy = nearest[i].map { items[$0].path }
    }
    applyContainmentSafety(&items)
}

/// Root (outermost candidate) of the containment family `item` belongs
/// to: follow `containedBy` links to the top. Items with the same root
/// form one family.
func containmentRoot(of item: Item, byPath: [String: Item]) -> String {
    var cur = item
    var seen: Set<String> = [cur.path]
    while let parentPath = cur.containedBy, let parent = byPath[parentPath], seen.insert(parent.path).inserted {
        cur = parent
    }
    return cur.path
}

/// Containment family rule (#14, fail-closed). Ancestors and their
/// contained descendants are counted as one item in every summary total,
/// so they must also share one effective verdict: a family is deletable
/// only when *every* member is safe on its own merits. Without this, a
/// child that passes its own (lower) gate — e.g. a 2-day-old `.build`
/// inside a scratch clone that fails the 14-day clone gate — is reported
/// `safe: true` while its bytes are excluded from the totals, and could
/// be carved out of a subtree the same report calls unsafe. Blocked
/// items name the nearest relative whose own verdict blocks the family.
/// The rule applies between candidates listed in the same scan; an item
/// whose containing candidate is not itself listed (e.g. its category
/// was not enabled) is judged standalone, as before.
func applyContainmentSafety(_ items: inout [Item]) {
    let byPath = Dictionary(items.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
    var families: [String: [Int]] = [:]
    for idx in items.indices {
        families[containmentRoot(of: items[idx], byPath: byPath), default: []].append(idx)
    }
    func distance(_ a: String, _ b: String) -> Int {
        let ac = a.split(separator: "/").map(String.init)
        let bc = b.split(separator: "/").map(String.init)
        var common = 0
        while common < min(ac.count, bc.count), ac[common] == bc[common] { common += 1 }
        return (ac.count - common) + (bc.count - common)
    }
    let ownSafe = items.map(\.safe)
    let ownReason = items.map(\.reason)
    for (root, members) in families where members.contains(where: { !ownSafe[$0] }) {
        for idx in members where ownSafe[idx] {
            let blockers = members.filter { $0 != idx && !ownSafe[$0] }
            guard let blocker = blockers.min(by: {
                let d0 = distance(items[idx].path, items[$0].path)
                let d1 = distance(items[idx].path, items[$1].path)
                return d0 != d1 ? d0 < d1 : byteOrderLess(items[$0].path, items[$1].path)
            }) else { continue }
            let blockerPath = items[blocker].path
            let blockerReason = ownReason[blocker]
            items[idx].safe = false
            if ScourPaths.isInside(child: items[idx].path, parent: blockerPath) {
                items[idx].reason = "contained in unsafe item \(blockerPath): \(blockerReason); a contained item is never deleted while its containing item is unsafe"
            } else if ScourPaths.isInside(child: blockerPath, parent: items[idx].path) {
                items[idx].reason = "contains unsafe item \(blockerPath): \(blockerReason); an item is never deleted while an item it contains is unsafe"
            } else {
                items[idx].reason = "shares containing item \(root) with unsafe item \(blockerPath): \(blockerReason); nested items are deleted only when every item in the containing item is safe"
            }
        }
    }
}

struct DeleteOutcome {
    var deleted: Bool
    /// `"deleted"`, `"trashed"`, `"failed"`, or `"skipped_unsafe"`.
    var verdict: String
    var reason: String
    var disposition: String? = nil
    var trashPath: String? = nil
}

/// Move an item to Trash, returning its Trash destination when known.
/// Seam builds move into `SCOUR_TRASH_DIR` (else `$HOME/.Trash`) so
/// fixture runs never touch the real Trash, which `trashItem` would
/// (it ignores `$HOME`). Production builds use `trashItem`.
func trashItem(at path: String) throws -> String? {
    #if SCOUR_TEST_SEAMS
    let dir = TestSeams.env("SCOUR_TRASH_DIR").map { ScourPaths.absolutize($0) }
        ?? (ScourPaths.home() + "/.Trash")
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let base = ScourPaths.basename(of: path)
    var dest = dir + "/" + base
    var n = 2
    while FileManager.default.fileExists(atPath: dest) {
        dest = dir + "/" + base + " \(n)"
        n += 1
    }
    try FileManager.default.moveItem(atPath: path, toPath: dest)
    return dest
    #else
    var resulting: NSURL?
    try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &resulting)
    return resulting?.path
    #endif
}

func deleteItem(_ item: Item, family: [Item] = [], config: ScourConfig, roots: [String], includeGlobal: Bool, freshBuildDays: Int, explicitOlderThan: Int?, git: String?, permanent: Bool = false, errors: inout [ScourErrorEntry]) -> DeleteOutcome {
    // Report-only categories (issue #8) are never deleted, even with --apply and even if re-check passed.
    // Hard boundary: no deletion path exists for backups/snapshots.
    if item.category.isReportOnly || item.reportOnly {
        let reason = "report-only category \(item.category.rawValue): never deleted by scour (no --apply path exists)"
        errors.append(ScourErrorEntry(path: item.path, message: reason))
        return DeleteOutcome(deleted: false, verdict: "skipped_unsafe", reason: reason)
    }
    // Re-check every guard immediately before deletion (SPEC invariant 7).
    // The re-check uses the same effective scope/freshness settings as the
    // scan that marked the item safe, so nothing the scan confined or
    // freshness-guarded can slip through at deletion time either. The
    // containment family rule (#14) is re-checked too: every other member
    // of the item's family is re-evaluated, so a containing (or contained)
    // item that flipped unsafe since the scan blocks this deletion even
    // when this item's own guards still pass.
    let home = ScourPaths.home()
    // Fresh oracles per deletion: the re-check re-queries simctl and ps
    // and re-reads the current DeviceSupport version, so state flipped
    // since the scan (booted device, started app, new OS support)
    // refuses deletion here even if the scan verdict was safe.
    let evaluator = SafetyEvaluator(
        home: home, roots: roots, protectedPaths: config.protectedPaths,
        scratchDirs: config.scratchDirs, includeGlobal: includeGlobal, git: git,
        simOracle: SimctlOracle(), runningApps: RunningAppsProvider(),
        deviceSupportNewestVersion: DeviceSupportVersion.newest(home: home),
        simulatorFloorDays: config.simulatorDays, xctestFloorDays: config.xctestDeviceDays
    )
    let threshold = ageThreshold(for: item.category, explicit: explicitOlderThan, config: config, freshBuildDays: freshBuildDays)
    let (safe, reason) = evaluator.evaluate(
        path: item.path, category: item.category, ageDays: item.ageDays,
        ageThreshold: threshold, recheck: true
    )
    guard safe else {
        errors.append(ScourErrorEntry(path: item.path, message: "skipped at deletion time: \(reason)"))
        return DeleteOutcome(deleted: false, verdict: "skipped_unsafe", reason: reason)
    }
    for member in family where member.path != item.path {
        let memberThreshold = ageThreshold(for: member.category, explicit: explicitOlderThan, config: config, freshBuildDays: freshBuildDays)
        let (memberSafe, memberReason) = evaluator.evaluate(
            path: member.path, category: member.category, ageDays: member.ageDays,
            ageThreshold: memberThreshold, recheck: true
        )
        guard memberSafe else {
            let familyReason = "nested item \(member.path) is unsafe at deletion time: \(memberReason); nested items are deleted only when every item in the containing item is safe"
            errors.append(ScourErrorEntry(path: item.path, message: "skipped at deletion time: \(familyReason)"))
            return DeleteOutcome(deleted: false, verdict: "skipped_unsafe", reason: familyReason)
        }
    }
    if item.category == .gitWorktree, let git {
        // Remove via git so the parent repo's worktree list stays consistent.
        if let main = mainWorktreePath(for: item.path, git: git) {
            let result = GitRunner.run(executable: git, args: ["-C", main, "worktree", "remove", item.path])
            if result.exitCode == 0, !ScourPaths.exists(item.path) {
                return DeleteOutcome(deleted: true, verdict: "deleted", reason: "", disposition: "worktree-removed")
            }
            errors.append(ScourErrorEntry(path: item.path, message: "git worktree remove failed"))
            return DeleteOutcome(deleted: false, verdict: "failed", reason: "git worktree remove failed")
        }
    }
    if item.category == .simulator || item.category == .xctestDevice {
        // Simulator devices are CoreSimulator-managed entities: delete
        // via `simctl delete <UDID>`, never raw rm (issue #4).
        let udid = ScourPaths.basename(of: item.path)
        let result = SimctlRunner.run(["delete", udid], timeoutSeconds: 120)
        if result.exitCode == 0, !result.timedOut, !ScourPaths.exists(item.path) {
            return DeleteOutcome(deleted: true, verdict: "deleted", reason: "", disposition: "simulator-deleted")
        }
        errors.append(ScourErrorEntry(path: item.path, message: "simctl delete \(udid) failed"))
        return DeleteOutcome(deleted: false, verdict: "failed", reason: "simctl delete \(udid) failed")
    }
    // Items already in Trash cannot be trashed again; removing them is
    // the permanent step that actually frees their bytes.
    let hardDelete = permanent || item.category == .trash
    do {
        if hardDelete {
            try FileManager.default.removeItem(atPath: item.path)
            if !ScourPaths.exists(item.path) {
                return DeleteOutcome(deleted: true, verdict: "deleted", reason: "", disposition: "deleted")
            }
        } else {
            let dest = try trashItem(at: item.path)
            if !ScourPaths.exists(item.path) {
                return DeleteOutcome(deleted: true, verdict: "trashed", reason: "", disposition: "trashed", trashPath: dest)
            }
        }
        errors.append(ScourErrorEntry(path: item.path, message: "delete failed: item still exists after removal attempt"))
        return DeleteOutcome(deleted: false, verdict: "failed", reason: "item still exists after removal attempt")
    } catch {
        errors.append(ScourErrorEntry(path: item.path, message: "delete failed: \(error.localizedDescription)"))
        return DeleteOutcome(deleted: false, verdict: "failed", reason: "delete failed: \(error.localizedDescription)")
    }
}

func mainWorktreePath(for worktree: String, git: String) -> String? {
    let result = GitRunner.run(executable: git, args: ["-C", worktree, "worktree", "list", "--porcelain"])
    guard result.exitCode == 0 else { return nil }
    for line in result.stdout.components(separatedBy: "\n") where line.hasPrefix("worktree ") {
        return String(line.dropFirst("worktree ".count))
    }
    return nil
}

func humanScan(command: String, mode: String, items: [Item], errors: [ScourErrorEntry], excluded: [ExcludedPath] = []) {
    print("scour \(command) (\(mode))")
    // Group by scope (root first, then global). Contained items are listed
    // under their own scope but excluded from all byte totals below.
    for scope in ["root", "global"] {
        let scoped = items.filter { $0.scope == scope }
        if scoped.isEmpty { continue }
        print("== scope: \(scope) ==")
        for item in scoped {
            let mark = item.safe ? "safe  " : "unsafe"
            var suffix = ""
            if let deleted = item.deleted {
                suffix = !deleted ? " not-deleted" : (item.disposition == "trashed" ? " trashed (recoverable; not freed until Trash is emptied)" : " deleted")
            }
            if let containedBy = item.containedBy {
                suffix += " (contained in \(containedBy); not counted separately)"
            }
            let ageText = item.ageDays < 0 ? "age-unknown" : "\(item.ageDays)d ago"
            var extra = ""
            if item.category == .iosBackup {
                if item.deviceNameKnown, let dn = item.deviceName { extra += " device=\"\(dn)\"" }
                else { extra += " device=unknown" }
                if item.backupDateKnown, let bd = item.backupDate { extra += " date=\(bd)" }
                else { extra += " date=unknown" }
            }
            if item.category == .timeMachineSnapshot {
                if item.snapshotDateKnown, let sd = item.snapshotDate { extra += " snapshot_date=\(sd)" }
                else { extra += " snapshot_date=unknown" }
                extra += item.snapshotSizeKnown ? " size_known" : " size=unknown"
            }
            if item.category == .orphanLeftover {
                let owner = item.ownerAppName ?? "unknown"
                let bid = item.ownerBundleID ?? "none"
                let basis = item.matchBasis ?? "unknown"
                suffix += " (owner=\(owner), bundle_id=\(bid), match_basis=\(basis))"
            }
            print("\(mark) \(item.category.rawValue)\t\(HumanFormat.bytes(item.bytes))\t\(item.fileCount) files\t\(ageText)\t\(item.path)\t— \(item.reason)\(extra)\(suffix)")
        }
    }
    // Totals count non-contained items only (no ancestor/descendant
    // double-counting); freed bytes use the JSON summary rule so a
    // contained item deleted on its own is credited exactly once.
    let counted = items.filter { $0.containedBy == nil }
    let total = counted.reduce(UInt64(0)) { $0 + $1.bytes }
    let reclaimable = counted.filter(\.safe).reduce(UInt64(0)) { $0 + $1.bytes }
    let counts = JSONOut.summaryCounts(items)
    var totalsLine = "\(items.count) items (\(counted.count) counted, \(items.count - counted.count) contained), \(HumanFormat.bytes(total)) total, \(HumanFormat.bytes(reclaimable)) reclaimable, \(HumanFormat.bytes(counts.freed)) freed"
    if counts.trashed > 0 { totalsLine += ", \(HumanFormat.bytes(counts.trashed)) trashed (recoverable; not freed until Trash is emptied)" }
    print(totalsLine)
    for item in items where item.pruneOnly {
        print("pnpm store: \(HumanFormat.bytes(item.bytes)) at \(item.path) — prune-only via `pnpm store prune`; reclaimable is prune-bounded/unknown and is not counted as reclaimable")
    }
    // Report-only totals (issue #8): iOS backups per-device and overall, plus snapshot totals.
    let iosItems = counted.filter { $0.category == .iosBackup }
    if !iosItems.isEmpty {
        var byDevice: [String: (count: Int, bytes: UInt64)] = [:]
        for it in iosItems {
            let dev = it.deviceNameKnown ? (it.deviceName ?? "unknown") : "unknown"
            var e = byDevice[dev] ?? (0, 0)
            e.count += 1; e.bytes += it.bytes
            byDevice[dev] = e
        }
        let overallBytes = iosItems.reduce(UInt64(0)) { $0 + $1.bytes }
        print("iOS backups: \(iosItems.count) backups, \(HumanFormat.bytes(overallBytes)) total (report-only; never auto-deleted)")
        for dev in byDevice.keys.sorted() {
            let e = byDevice[dev]!
            print("  device \"\(dev)\": \(e.count) backups, \(HumanFormat.bytes(e.bytes))")
        }
        print("  To remove, delete in Finder or run `rm -rf \"~/Library/Application Support/MobileSync/Backup/<UDID>\"` (not executed by scour)")
    }
    let tmItems = counted.filter { $0.category == .timeMachineSnapshot }
    if !tmItems.isEmpty {
        let totalBytes: UInt64 = tmItems.reduce(0) { $0 + $1.bytes }
        let knownBytes: UInt64 = tmItems.filter(\.snapshotSizeKnown).reduce(0) { $0 + $1.bytes }
        let unknownCount = tmItems.filter { !$0.snapshotSizeKnown }.count
        print("Time Machine snapshots: \(tmItems.count) snapshots, \(HumanFormat.bytes(totalBytes)) counted (size \(unknownCount) unknown — tmutil does not attribute size per snapshot; report `unknown` rather than estimating)")
        print("  total footprint where determinable: \(HumanFormat.bytes(knownBytes)) known, \(unknownCount) snapshots size unknown")
        print("  To thin (requires privilege, not executed by scour): `sudo tmutil thinlocalsnapshots / 1000000000 4` or `sudo tmutil deletelocalsnapshots <date>`")
    }
    for item in items where item.reportOnly {
        // Already covered in per-category totals, but surface a one-line note for any report-only item.
        if item.category == .iosBackup || item.category == .timeMachineSnapshot { continue }
        print("report-only \(item.category.rawValue): \(item.path) — \(item.reason)")
    }
    if !excluded.isEmpty {
        print("== excluded mounted/phantom paths (not walked, not counted in totals) ==")
        for ex in excluded {
            print("excluded\t\(ex.path)\t— \(ex.reason)")
        }
    }
    for e in errors { print("error: \(e.path): \(e.message)") }
}

func runDoctor(json: Bool, configPath: String) -> Int32 {
    let home = ScourPaths.home()
    var configDetail = ""
    var configStatus = "ok"
    var config = ScourConfig.defaults(home: home)
    let configExists = FileManager.default.fileExists(atPath: configPath)
    do {
        config = try ScourConfig.load(path: configPath)
        configDetail = configExists
            ? "\(configPath) loaded, \(config.protectedPaths.count) protected paths"
            : "no config file at \(configPath); defaults used"
        if config.protectedPaths.isEmpty {
            // An empty protected list means NOTHING is protected from
            // deletion. That must be loud, not a silent "ok" (#11).
            configStatus = "warn"
            configDetail += "; WARNING: protected list is empty — no paths are protected from deletion"
        }
    } catch let e as ConfigError {
        configStatus = "fail"
        configDetail = e.message
    } catch {
        configStatus = "fail"
        configDetail = "config load failed: \(error.localizedDescription)"
    }
    var checks: [(name: String, status: String, detail: String)] = []
    checks.append((name: "config", status: configStatus, detail: configDetail))

    if let git = GitRunner.findGit() {
        let r = GitRunner.run(executable: git, args: ["--version"], timeoutSeconds: 5)
        let first = r.stdout.components(separatedBy: "\n").first ?? "git"
        checks.append((name: "git", status: r.exitCode == 0 ? "ok" : "fail", detail: "\(first) found at \(git)"))
    } else {
        checks.append((name: "git", status: "fail", detail: "git not found in PATH; git-guarded items will be treated as unsafe"))
    }

    let libraryPaths = [home + "/Library", home + "/Library/Developer/Xcode/DerivedData", home + "/Library/Caches"]
    var unreadable: [String] = []
    for p in libraryPaths where ScourPaths.exists(p) {
        do { _ = try FileManager.default.contentsOfDirectory(atPath: p) } catch { unreadable.append(p) }
    }
    // Shallow by necessity: doctor only lists top-level directories, so a
    // pass does NOT prove deep TCC grants. Say so explicitly rather than
    // reporting an unqualified "ok" (#11).
    if unreadable.isEmpty, libraryPaths.contains(where: { ScourPaths.exists($0) }) {
        checks.append((name: "full-disk-access", status: "ok", detail: "Library paths readable (shallow check: top-level listings only; deeper TCC denials may still block scans — per-path errors will be reported during scan)"))
    } else if !ScourPaths.exists(home + "/Library") {
        checks.append((name: "full-disk-access", status: "warn", detail: "no Library directory under \(home) (shallow check: top-level listings only)"))
    } else {
        checks.append((name: "full-disk-access", status: "warn", detail: "some Library paths unreadable: \(unreadable.joined(separator: ", ")) (shallow check: top-level listings only)"))
    }

    var vfs = statfs()
    let freeGiB: Double
    if statfs("/", &vfs) == 0 {
        freeGiB = Double(vfs.f_bavail) * Double(vfs.f_bsize) / 1_073_741_824.0
        let detail = String(format: "%.2f GiB free on /", freeGiB)
        checks.append((name: "disk-free", status: freeGiB >= 1.0 ? "ok" : "warn", detail: detail))
    } else {
        checks.append((name: "disk-free", status: "warn", detail: "could not determine free disk space"))
    }

    let known = [
        home + "/Library/Developer/Xcode/DerivedData",
        home + "/Library/Caches/Homebrew",
        home + "/.cargo/registry/cache",
        home + "/.npm/_cacache",
        home + "/Library/pnpm/store",
        home + "/.cache/uv",
        home + "/Library/Caches/pip",
        home + "/Library/Application Support/MobileSync/Backup",
        home + "/Library/Developer/CoreSimulator/Devices",
        home + "/Library/Developer/Xcode/iOS DeviceSupport",
        home + "/.gradle/caches",
        home + "/.m2/repository",
        home + "/.bun/install/cache",
        home + "/Library/Caches",
        home + "/Library/Logs",
    ]
    let present = known.filter { ScourPaths.exists($0) }.count
    checks.append((name: "category-locations", status: present > 0 ? "ok" : "warn", detail: "\(present) of \(known.count) known cache/DerivedData locations present under \(home)"))

    // v1.1 (#4): simulator discovery ships, but it is useless without
    // simctl — say so plainly instead of silently reporting zero safe
    // devices (unknown state fails closed in scans either way).
    if SimctlRunner.available() {
        checks.append((name: "simulator", status: "ok", detail: "simctl available; simulator/xctest-device categories are opt-in (--category + --include-global-caches) and require known Shutdown state past the recency threshold"))
    } else {
        checks.append((name: "simulator", status: "warn", detail: "simctl unavailable; simulator devices are reported with unknown state and are never safe (fail-closed)"))
    }

    // Report-only categories (issue #8): doctor reports their discoverability.
    let backupRoot = home + "/Library/Application Support/MobileSync/Backup"
    if ScourPaths.exists(backupRoot) {
        let backupCount: Int
        do {
            backupCount = try FileManager.default.contentsOfDirectory(atPath: backupRoot).filter { !$0.hasPrefix(".") }.count
        } catch {
            backupCount = -1
        }
        if backupCount >= 0 {
            checks.append((name: "ios-backup", status: "ok", detail: "iOS backups: \(backupCount) backups under \(backupRoot) (report-only; never auto-deleted; see `scour scan --category ios-backup --include-global-caches --json`)"))
        } else {
            checks.append((name: "ios-backup", status: "warn", detail: "iOS backup location \(backupRoot) present but unreadable"))
        }
    } else {
        checks.append((name: "ios-backup", status: "ok", detail: "iOS backups: none found under \(backupRoot) (report-only)"))
    }
    if let tmutil = TMSnapshotScanner.findTmutil() {
        let (names, err) = TMSnapshotScanner.listSnapshots(tmutil: tmutil)
        if let err {
            checks.append((name: "time-machine-snapshot", status: "warn", detail: "tmutil found at \(tmutil) but listlocalsnapshots failed: \(err) (report-only)"))
        } else {
            checks.append((name: "time-machine-snapshot", status: names.isEmpty ? "ok" : "ok", detail: "Time Machine snapshots: \(names.count) local snapshots via tmutil (report-only; thin via `sudo tmutil thinlocalsnapshots / …`; see `scour scan --category time-machine-snapshot --include-global-caches --json`) — sizes unknown, not estimated"))
        }
    } else if TestSeams.env("SCOUR_FAKE_TMUTIL_OUTPUT") != nil {
        checks.append((name: "time-machine-snapshot", status: "ok", detail: "Time Machine snapshots: fake tmutil output via SCOUR_FAKE_TMUTIL_OUTPUT (report-only test fixture)"))
    } else {
        checks.append((name: "time-machine-snapshot", status: "warn", detail: "tmutil not found; Time Machine snapshot discovery unavailable (report-only; install Xcode Command Line Tools or ensure /usr/bin/tmutil is executable)"))
    }

    if json {
        print(JSONOut.doctorJSON(checks: checks, errors: []))
    } else {
        print("scour doctor")
        for c in checks { print("\(c.status)\t\(c.name)\t\(c.detail)") }
        if configStatus == "fail" { print("error: \(configDetail)") }
    }
    _ = config
    return checks.contains { $0.status == "fail" } ? 1 : 0
}

// MARK: - main

let opts = parseArgs(Array(CommandLine.arguments.dropFirst()))
let home = ScourPaths.home()
let configPath = opts.configPath.map { ScourPaths.absolutize($0) } ?? (home + "/.config/scour/config.toml")

if opts.command == "doctor" {
    exit(runDoctor(json: opts.json, configPath: configPath))
}

if opts.command == "analyze" {
    let analyzeTarget = opts.analyzeTargets.first ?? opts.rootsArg.first
    exit(runAnalyze(json: opts.json, targetRaw: analyzeTarget,
                    top: opts.top ?? 10, maxDepth: opts.maxDepth ?? 3,
                    configPath: configPath))
}
if opts.command == "status" {
    let statusConfig: ScourConfig
    do {
        statusConfig = try ScourConfig.load(path: configPath)
    } catch let e as ConfigError {
        FileHandle.standardError.write(Data(("scour: \(e.message)\n").utf8))
        exit(2)
    } catch {
        FileHandle.standardError.write(Data("scour: config load failed: \(error.localizedDescription)\n".utf8))
        exit(2)
    }
    exit(runStatus(json: opts.json, config: statusConfig, git: GitRunner.findGit()))
}

let config: ScourConfig
do {
    config = try ScourConfig.load(path: configPath)
} catch let e as ConfigError {
    FileHandle.standardError.write(Data(("scour: \(e.message)\n").utf8))
    exit(2)
} catch {
    FileHandle.standardError.write(Data("scour: config load failed: \(error.localizedDescription)\n".utf8))
    exit(2)
}

if opts.command == "optimize", let taskName = opts.optimizeTask {
    exit(OptimizeEngine.run(taskName: taskName, json: opts.json, apply: opts.apply, config: config))
}

let roots: [String] = opts.rootsArg.isEmpty
    ? config.roots
    : opts.rootsArg.map { ScourPaths.absolutize($0) }

let enabled: [Category]
if opts.hasCategoryArg {
    let wanted = Set(opts.categoriesArg)
    enabled = Category.allCases.filter { wanted.contains($0.rawValue) }
} else {
    enabled = Category.defaultOrder.filter { !config.disabledCategories.contains($0.rawValue) }
}

let git = GitRunner.findGit()
// Effective scope/freshness settings shared by scan-time verdicts and
// deletion-time re-checks: CLI flags OR into the config values.
let rootCoversHomeForApply = roots.contains { ScourPaths.isInside(child: home, parent: $0) }
let effectiveIncludeGlobal = opts.includeGlobalCaches || config.includeGlobalCaches || rootCoversHomeForApply
let effectiveFreshBuildDays = opts.freshBuildDays ?? config.freshBuildDays
// Parse the selection before any discovery/deletion: malformed input is
// a usage error (exit 2) and guarantees nothing is deleted.
let selection: Selection?
do {
    selection = try Selection.load(filePath: opts.selectionFile, extraPaths: opts.selectionPaths)
} catch let e as SelectionError {
    FileHandle.standardError.write(Data(("scour: \(e.message)\n").utf8))
    exit(2)
} catch {
    FileHandle.standardError.write(Data("scour: invalid selection: \(error.localizedDescription)\n".utf8))
    exit(2)
}

let mode = opts.command == "scan" ? "report" : (opts.apply ? "apply" : "dry-run")
let reporter = ProgressReporter(enabled: opts.progress, command: opts.command, mode: mode)
var errors: [ScourErrorEntry] = []
var excludedPaths: [ExcludedPath] = []
var items = collectItems(
    opts: opts, config: config, roots: roots, enabled: enabled,
    includeGlobal: effectiveIncludeGlobal, freshBuildDays: effectiveFreshBuildDays,
    git: git, errors: &errors, excluded: &excludedPaths, reporter: reporter
)

// Selection flags (SPEC "Selection"): path selection is exact and
// safety-independent (unsafe path-selected items are refused below);
// category selection expands to currently-safe items only.
var unknownSelectedPaths: [String] = []
if let selection {
    var itemPathSet = Set<String>()
    for idx in items.indices {
        let norm = ScourPaths.normalize(items[idx].path)
        itemPathSet.insert(norm)
        let byPath = selection.pathSet.contains(norm)
        let byCategory = selection.categories.contains(items[idx].category)
        items[idx].pathSelected = byPath
        items[idx].selected = byPath || (byCategory && items[idx].safe)
    }
    unknownSelectedPaths = selection.paths.filter { !itemPathSet.contains(ScourPaths.normalize($0)) }
}

if opts.command == "clean", opts.apply {
    // Denominator for delete-phase percent: items this run will resolve
    // (attempt or refuse). Legacy mode resolves safe items; selection
    // mode resolves selected items.
    reporter.setDeleteTotal(selection != nil
        ? items.filter { $0.selected == true }.count
        : items.filter { $0.safe }.count)
    // Items are sorted by path, so ancestors precede their contained
    // descendants. Process top-level items first; a contained item whose
    // ancestor was deleted is already gone with it (its bytes were freed
    // as part of the ancestor and are excluded from freed_bytes).
    var deletedByPath: [String: Bool] = [:]
    var dispositionByPath: [String: String] = [:]
    var trashPathByPath: [String: String] = [:]
    // Containment families for the deletion-time recheck (#14): deleting
    // any member re-evaluates every other member of its family.
    let itemsByPath = Dictionary(items.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
    var familyByRoot: [String: [Item]] = [:]
    for item in items {
        familyByRoot[containmentRoot(of: item, byPath: itemsByPath), default: []].append(item)
    }
    let orderedIndices = items.indices.filter { items[$0].containedBy == nil }
        + items.indices.filter { items[$0].containedBy != nil }
    for idx in orderedIndices {
        let item = items[idx]
        let isContained = item.containedBy != nil
        if isContained, deletedByPath[item.containedBy!] == true {
            items[idx].deleted = true
            let disp = dispositionByPath[item.containedBy!]
            items[idx].disposition = disp
            items[idx].trashPath = trashPathByPath[item.containedBy!]
            reporter.itemDeleteStarted(item)
            if disp == "trashed" {
                reporter.itemTrashed(item, bytesTrashed: 0, trashPath: items[idx].trashPath)
            } else {
                reporter.itemDeleted(item, bytesFreed: 0)
            }
            deletedByPath[item.path] = true
            if let disp { dispositionByPath[item.path] = disp }
            if let tp = items[idx].trashPath { trashPathByPath[item.path] = tp }
            continue
        }
        if selection != nil {
            if item.selected != true {
                items[idx].deleted = false
                deletedByPath[item.path] = false
                continue
            }
            if !item.safe {
                errors.append(ScourErrorEntry(path: item.path, message: "selected item refused (unsafe): \(item.reason)"))
                reporter.itemSkippedUnsafe(item, reason: item.reason)
                items[idx].deleted = false
                deletedByPath[item.path] = false
                continue
            }
        } else if !item.safe {
            items[idx].deleted = false
            deletedByPath[item.path] = false
            continue
        }
        reporter.itemDeleteStarted(item)
        let family = familyByRoot[containmentRoot(of: item, byPath: itemsByPath)] ?? [item]
        let outcome = deleteItem(item, family: family, config: config, roots: roots, includeGlobal: effectiveIncludeGlobal, freshBuildDays: effectiveFreshBuildDays, explicitOlderThan: opts.olderThan, git: git, permanent: opts.permanent, errors: &errors)
        items[idx].deleted = outcome.deleted
        items[idx].disposition = outcome.disposition
        items[idx].trashPath = outcome.trashPath
        deletedByPath[item.path] = outcome.deleted
        if let disp = outcome.disposition { dispositionByPath[item.path] = disp }
        if let tp = outcome.trashPath { trashPathByPath[item.path] = tp }
        switch outcome.verdict {
        case "trashed":
            reporter.itemTrashed(item, bytesTrashed: item.bytes, trashPath: outcome.trashPath)
        case "deleted":
            // This item was deleted on its own merits (the with-ancestor
            // case returned earlier with 0), so its bytes are freed
            // exactly once here — including for a contained item whose
            // ancestor survives. Keeps sum(bytes_freed) == freed_bytes.
            reporter.itemDeleted(item, bytesFreed: item.bytes)
        case "failed":
            reporter.itemDeleteFailed(item, reason: outcome.reason)
        case "skipped_unsafe":
            reporter.itemSkippedUnsafe(item, reason: outcome.reason)
        default:
            break
        }
    }
    if selection != nil {
        for p in unknownSelectedPaths.sorted(by: byteOrderLess) {
            let reason = "selected path was not discovered as a candidate (unknown, unsafe, or outside scope); refused"
            errors.append(ScourErrorEntry(path: p, message: reason))
            reporter.itemSkippedUnsafe(itemPath: p, category: nil, bytes: 0, reason: reason)
        }
    }
}

if selection != nil, mode == "dry-run" {
    // Preview of exactly the selection: refused path-selected items and
    // unknown paths are reported (exit 1) but nothing is deleted. The
    // JSON document still carries the full preview set.
    for item in items where item.pathSelected && !item.safe {
        errors.append(ScourErrorEntry(path: item.path, message: "selected item refused (unsafe): \(item.reason)"))
    }
    for p in unknownSelectedPaths.sorted(by: byteOrderLess) {
        errors.append(ScourErrorEntry(path: p, message: "selected path was not discovered as a candidate (unknown, unsafe, or outside scope); refused"))
    }
}

// Terminal progress event: totals recomputed from the final items by
// the summary rules, so they equal the JSON summary by construction.
reporter.finish(items: items, deletedCount: items.filter { $0.deleted == true }.count)

if opts.json {
    print(JSONOut.scanJSON(
        command: opts.command, mode: mode, roots: roots, categories: enabled,
        olderThanDays: opts.olderThan ?? 0, includeGlobalCaches: effectiveIncludeGlobal,
        items: items, errors: errors, selection: selection, excludedPaths: excludedPaths, permanent: opts.permanent
    ))
} else {
    humanScan(command: opts.command, mode: mode, items: items, errors: errors, excluded: excludedPaths)
}
exit(errors.isEmpty ? 0 : 1)
