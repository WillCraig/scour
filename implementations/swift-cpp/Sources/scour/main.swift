import Darwin
import Foundation

let scourVersion = "0.1.0"

let helpText = """
scour — fast, safe cleanup of macOS developer disk junk

USAGE:
  scour scan [--json] [--category <list>] [--older-than <days>] [--root <dir>]... [--config <path>]
  scour clean [--json] [--apply] [--category <list>] [--older-than <days>] [--root <dir>]... [--config <path>]
  scour doctor [--json] [--config <path>]

COMMANDS:
  scan     Find reclaimable items and report sizes. Never modifies anything.
  clean    Like scan, then delete safe items only if --apply is given (dry run by default).
  doctor   Check config, git, Full Disk Access, disk space, and known locations.

FLAGS:
  --json              Emit schema_version 1 JSON on stdout.
  --category <list>   Comma-separated category ids (default: all enabled).
  --older-than <days> Only consider items whose newest file is at least <days> old (0 = no filter).
  --root <dir>        Root to scan for project-local artifacts (repeatable; default from config).
  --apply             clean only: actually delete. Without it, clean is a dry run.
  --config <path>     Config file (default ~/.config/scour/config.toml).
  --version           Print version.
  --help              Print this help.

SAFETY: dry-run by default; protected paths, dirty/unpushed git state, and
symlinks are never deleted. See docs/SPEC.md.
"""

struct Options {
    var command: String = ""
    var json = false
    var apply = false
    var categoriesArg: [String] = []
    var hasCategoryArg = false
    var olderThan: Int? = nil
    var rootsArg: [String] = []
    var configPath: String? = nil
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
        case "scan", "clean", "doctor":
            if sawCommand { failUsage("multiple commands given") }
            sawCommand = true
            opts.command = arg
        case "--json":
            opts.json = true
        case "--apply":
            opts.apply = true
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
            } else if arg.hasPrefix("--config=") {
                opts.configPath = String(arg.dropFirst("--config=".count))
            } else if arg.hasPrefix("-") {
                failUsage("unknown flag '\(arg)'")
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
    if opts.apply && opts.command != "clean" {
        failUsage("--apply is only valid for clean")
    }
    // Validate categories against the known set (including Phase 1.5 simulator).
    for raw in opts.categoriesArg {
        if Category(rawValue: raw) == nil {
            failUsage("unknown category '\(raw)'")
        }
    }
    return opts
}

func ageThreshold(for category: Category, explicit: Int?, config: ScourConfig) -> Int {
    if let explicit { return explicit }
    switch category {
    case .gitWorktree: return config.gitWorktreeDays
    case .scratchClone: return config.scratchCloneDays
    case .derivedData, .xcresult, .swiftBuild, .rustTarget, .nodeModules, .nextBuild,
         .homebrewCache, .cargoCache, .npmCache, .pythonCache, .simulator:
        return 0
    }
}

func byteOrderLess(_ a: String, _ b: String) -> Bool {
    Array(a.utf8).lexicographicallyPrecedes(Array(b.utf8))
}

func collectItems(
    opts: Options, config: ScourConfig, roots: [String], enabled: [Category],
    git: String?, errors: inout [ScourErrorEntry]
) -> [Item] {
    let home = ScourPaths.home()
    var discovery = Discovery()
    let enabledSet = Set(enabled)
    for root in roots {
        discovery.scanRoot(root, enabled: enabledSet)
    }
    // Known locations (DerivedData + caches hang off HOME, not the roots).
    discovery.scanKnownChildren(base: home + "/Library/Developer/Xcode/DerivedData", category: .derivedData, enabled: enabledSet)
    discovery.scanKnownItem(path: home + "/Library/Caches/Homebrew", category: .homebrewCache, enabled: enabledSet)
    discovery.scanKnownItem(path: home + "/.cargo/registry/cache", category: .cargoCache, enabled: enabledSet)
    discovery.scanKnownItem(path: home + "/.cargo/git/checkouts", category: .cargoCache, enabled: enabledSet)
    discovery.scanKnownItem(path: home + "/.npm/_cacache", category: .npmCache, enabled: enabledSet)
    discovery.scanKnownItem(path: home + "/Library/pnpm/store", category: .npmCache, enabled: enabledSet)
    discovery.scanKnownItem(path: home + "/.cache/uv", category: .pythonCache, enabled: enabledSet)
    discovery.scanKnownItem(path: home + "/Library/Caches/pip", category: .pythonCache, enabled: enabledSet)
    discovery.scanScratch(dirs: config.scratchDirs, enabled: enabledSet)
    discovery.scanWorktrees(git: git, enabled: enabledSet)
    errors.append(contentsOf: discovery.errors)

    let evaluator = SafetyEvaluator(
        home: home, roots: roots, protectedPaths: config.protectedPaths,
        scratchDirs: config.scratchDirs, git: git
    )
    let candidateRepos = discovery.candidates.compactMap {
        GitGuard.enclosingRepo(for: $0.path, home: home)
    }
    evaluator.prewarm(repos: candidateRepos)
    let now = Int64(Date().timeIntervalSince1970)
    var items: [Item] = []
    for cand in discovery.candidates {
        // Top-level dirs can never be items.
        if cand.path == "/" || cand.path == home || roots.contains(cand.path) { continue }
        let stats: WalkStats
        if cand.isSymlink {
            var s = WalkStats()
            if let st = ScourPaths.lstat(cand.path) {
                s.bytes = UInt64(st.st_blocks) * 512
                s.newestMtime = Int64(st.st_mtimespec.tv_sec)
            }
            stats = s
        } else {
            stats = WalkerBridge.walk(path: cand.path)
            for e in stats.errors {
                errors.append(ScourErrorEntry(path: e, message: "unreadable during walk"))
            }
        }
        let ageDays = max(0, Int((now - stats.newestMtime) / 86400))
        // An explicit --older-than filters items out entirely; category
        // defaults (git/scratch) keep too-recent items listed as unsafe.
        if let explicit = opts.olderThan, ageDays < explicit {
            continue
        }
        let threshold = ageThreshold(for: cand.category, explicit: opts.olderThan, config: config)
        let (safe, reason) = evaluator.evaluate(
            path: cand.path, category: cand.category, ageDays: ageDays,
            ageThreshold: threshold, recheck: false
        )
        items.append(Item(
            path: cand.path, category: cand.category, bytes: stats.bytes,
            fileCount: stats.fileCount, ageDays: ageDays, safe: safe, reason: reason,
            deleted: nil, isSymlink: cand.isSymlink
        ))
    }
    items.sort { byteOrderLess($0.path, $1.path) }
    return items
}

func deleteItem(_ item: Item, config: ScourConfig, roots: [String], git: String?, errors: inout [ScourErrorEntry]) -> Bool {
    // Re-check every guard immediately before deletion (SPEC invariant 7).
    let home = ScourPaths.home()
    let evaluator = SafetyEvaluator(
        home: home, roots: roots, protectedPaths: config.protectedPaths,
        scratchDirs: config.scratchDirs, git: git
    )
    let threshold = ageThreshold(for: item.category, explicit: nil, config: config)
    let (safe, reason) = evaluator.evaluate(
        path: item.path, category: item.category, ageDays: item.ageDays,
        ageThreshold: threshold, recheck: true
    )
    guard safe else {
        errors.append(ScourErrorEntry(path: item.path, message: "skipped at deletion time: \(reason)"))
        return false
    }
    if item.category == .gitWorktree, let git {
        // Remove via git so the parent repo's worktree list stays consistent.
        if let main = mainWorktreePath(for: item.path, git: git) {
            let result = GitRunner.run(executable: git, args: ["-C", main, "worktree", "remove", item.path])
            if result.exitCode == 0, !ScourPaths.exists(item.path) { return true }
            errors.append(ScourErrorEntry(path: item.path, message: "git worktree remove failed"))
            return false
        }
    }
    do {
        try FileManager.default.removeItem(atPath: item.path)
        return !ScourPaths.exists(item.path)
    } catch {
        errors.append(ScourErrorEntry(path: item.path, message: "delete failed: \(error.localizedDescription)"))
        return false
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

func humanScan(command: String, mode: String, items: [Item], errors: [ScourErrorEntry]) {
    print("scour \(command) (\(mode))")
    for item in items {
        let mark = item.safe ? "safe  " : "unsafe"
        var suffix = ""
        if let deleted = item.deleted { suffix = deleted ? " deleted" : " not-deleted" }
        print("\(mark) \(item.category.rawValue)\t\(item.bytes) bytes\t\(item.fileCount) files\t\(item.ageDays)d ago\t\(item.path)\t— \(item.reason)\(suffix)")
    }
    let total = items.reduce(UInt64(0)) { $0 + $1.bytes }
    let reclaimable = items.filter(\.safe).reduce(UInt64(0)) { $0 + $1.bytes }
    let freed = items.filter { $0.deleted == true }.reduce(UInt64(0)) { $0 + $1.bytes }
    print("\(items.count) items, \(total) bytes total, \(reclaimable) reclaimable, \(freed) freed")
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
    if unreadable.isEmpty, libraryPaths.contains(where: { ScourPaths.exists($0) }) {
        checks.append((name: "full-disk-access", status: "ok", detail: "Library paths readable"))
    } else if !ScourPaths.exists(home + "/Library") {
        checks.append((name: "full-disk-access", status: "warn", detail: "no Library directory under \(home)"))
    } else {
        checks.append((name: "full-disk-access", status: "warn", detail: "some Library paths unreadable: \(unreadable.joined(separator: ", "))"))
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
    ]
    let present = known.filter { ScourPaths.exists($0) }.count
    checks.append((name: "category-locations", status: present > 0 ? "ok" : "warn", detail: "\(present) of \(known.count) known cache/DerivedData locations present under \(home)"))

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
var errors: [ScourErrorEntry] = []
var items = collectItems(opts: opts, config: config, roots: roots, enabled: enabled, git: git, errors: &errors)

let mode = opts.command == "scan" ? "report" : (opts.apply ? "apply" : "dry-run")
if opts.command == "clean", opts.apply {
    for idx in items.indices where items[idx].safe {
        let ok = deleteItem(items[idx], config: config, roots: roots, git: git, errors: &errors)
        items[idx].deleted = ok
    }
    for idx in items.indices where !items[idx].safe {
        items[idx].deleted = false
    }
}

if opts.json {
    print(JSONOut.scanJSON(
        command: opts.command, mode: mode, roots: roots, categories: enabled,
        olderThanDays: opts.olderThan ?? 0, items: items, errors: errors
    ))
} else {
    humanScan(command: opts.command, mode: mode, items: items, errors: errors)
}
exit(errors.isEmpty ? 0 : 1)
