import Darwin
import Foundation

// Named, one-at-a-time maintenance tasks (SPEC "Optimize tasks", issue #7).
//
// Safety model:
// - Dry run by default; only `--apply` may mutate, and only for the three
//   cache tasks.
// - Tasks needing privilege or system-managed tools are report-only: scour
//   prints the command a user may run themselves and never executes it (no
//   sudo, ever).
// - File mutations are confined to fixed user cache paths under
//   `$HOME/Library/Caches`. System paths, protected config paths, targets
//   containing protected paths, symlinks (including symlinked ancestors),
//   cross-device targets, and targets held open by a running process are
//   refused fail-closed.
// - Deletion never follows symlinks (lstat each entry; symlinks are
//   unlinked, not traversed) and re-runs every guard immediately before
//   removal.
enum OptimizeTask: String, CaseIterable {
    case flushDNS = "flush-dns"
    case rebuildLaunchServices = "rebuild-launch-services"
    case clearFontCaches = "clear-font-caches"
    case resetQuickLookCache = "reset-quicklook-cache"
    case clearIconCache = "clear-icon-cache"

    var description: String {
        switch self {
        case .flushDNS:
            return "Flushes the macOS DNS cache."
        case .rebuildLaunchServices:
            return "Rebuilds the Launch Services database (app/UTI associations)."
        case .clearFontCaches:
            return "Clears user font cache directories so macOS rebuilds them."
        case .resetQuickLookCache:
            return "Clears the user Quick Look thumbnail/preview cache."
        case .clearIconCache:
            return "Clears user icon cache data so macOS rebuilds icons."
        }
    }

    var usefulWhen: String {
        switch self {
        case .flushDNS:
            return "After network or hosts changes when stale DNS resolution is suspected."
        case .rebuildLaunchServices:
            return "After installing or moving many apps, or when Open With lists are stale/duplicated."
        case .clearFontCaches:
            return "Corrupt or missing fonts, Font Book issues, or after font-library changes."
        case .resetQuickLookCache:
            return "Stale or wrong previews/thumbnails in Finder."
        case .clearIconCache:
            return "Wrong, generic, or stale Finder icons after app updates or moves."
        }
    }

    var risk: String {
        switch self {
        case .flushDNS:
            return "Low risk; transient. Usually requires administrator privileges, so scour only reports the command."
        case .rebuildLaunchServices:
            return "Low risk; macOS rebuilds/repairs associations. May briefly affect default-app resolution. System-managed database: report-only."
        case .clearFontCaches:
            return "Low risk; fonts re-cache on demand. Brief first-use lag."
        case .resetQuickLookCache:
            return "Low risk; previews regenerate on demand."
        case .clearIconCache:
            return "Low risk; icons regenerate. Brief Finder/icon lag possible."
        }
    }

    /// Tasks that need root or operate on system-managed databases are
    /// report-only. They never mutate and never invoke sudo.
    var reportOnly: Bool {
        switch self {
        case .flushDNS, .rebuildLaunchServices:
            return true
        case .clearFontCaches, .resetQuickLookCache, .clearIconCache:
            return false
        }
    }

    var requiresPrivilege: Bool {
        switch self {
        case .flushDNS:
            return true
        case .rebuildLaunchServices, .clearFontCaches, .resetQuickLookCache, .clearIconCache:
            return false
        }
    }

    var manualCommand: String? {
        switch self {
        case .flushDNS:
            return "sudo dscacheutil -flushcache && sudo killall -HUP mDNSResponder"
        case .rebuildLaunchServices:
            return "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -kill -r -domain local -domain system -domain user"
        case .clearFontCaches, .resetQuickLookCache, .clearIconCache:
            return nil
        }
    }

    /// Path components relative to `$HOME`. Fixed per task; no user-supplied
    /// paths are ever accepted for optimize tasks.
    var relativeTargets: [[String]] {
        switch self {
        case .flushDNS, .rebuildLaunchServices:
            return []
        case .clearFontCaches:
            return [
                ["Library", "Caches", "com.apple.FontRegistry"],
                ["Library", "Caches", "com.apple.ATS"],
            ]
        case .resetQuickLookCache:
            return [
                ["Library", "Caches", "com.apple.QuickLook.thumbnailcache"],
            ]
        case .clearIconCache:
            return [
                ["Library", "Caches", "com.apple.iconservices.store"],
            ]
        }
    }
}

let optimizeHelpText = """
scour optimize — named, one-at-a-time maintenance tasks (dry run by default)

USAGE:
    scour optimize <task> [--json] [--apply] [--config <path>]
    scour optimize --help

TASKS:
    flush-dns               Flush the macOS DNS cache (requires privilege; report-only)
    rebuild-launch-services Rebuild the Launch Services database (report-only)
    clear-font-caches       Clear user font caches
    reset-quicklook-cache   Reset user Quick Look thumbnail/preview cache
    clear-icon-cache        Clear user icon caches

Only one task runs at a time; there is no "optimize all". Without --apply
nothing is deleted or modified. Tasks that need privilege or touch
system-managed databases report the command instead of running it — scour
never invokes sudo. Cache deletions are confined to fixed user cache paths
under $HOME/Library/Caches, honor protected config paths, refuse symlinks,
and re-check guard conditions immediately before deletion.

Excluded on purpose (never offered as scour tasks): Spotlight index rebuild
and inactive-memory purge. See docs/SPEC.md.
"""

struct OptimizeTargetResult {
    var path: String
    var action: String // report_only | absent | would_remove | removed | skipped | failed
    var safe: Bool
    var reason: String
    var exists: Bool
    var bytes: UInt64
    var fileCount: UInt64
    var deleted: Bool
}

struct OptimizePreflight {
    var safe: Bool
    var reason: String
    var exists: Bool
    var isDirectory: Bool
    var bytes: UInt64
    var fileCount: UInt64
    var probeFailed: Bool
}

enum OptimizeEngine {
    /// Probe for a running process holding files inside `path` open. Returns
    /// (conflictPids, error). Any failure to probe is surfaced and treated
    /// as fail-closed by the caller.
    static func openOwnerProbe(path: String) -> (conflict: String?, error: String?) {
        let lsof = "/usr/sbin/lsof"
        guard FileManager.default.isExecutableFile(atPath: lsof) else {
            return (nil, "owner-conflict probe unavailable (/usr/sbin/lsof missing); refusing")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: lsof)
        p.arguments = ["-t", "+D", path]
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        do {
            try p.run()
        } catch {
            return (nil, "owner-conflict probe failed to start: \(error.localizedDescription); refusing")
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        _ = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let outStr = String(data: outData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // lsof can report matching PIDs while still exiting 1 (observed
        // with `+D` on macOS), so non-empty stdout is authoritative for a
        // conflict; an empty result with status 1 means no open owner.
        if !outStr.isEmpty {
            let pids = outStr.split(whereSeparator: { $0 == "\n" || $0 == " " }).prefix(5).joined(separator: ", ")
            return (pids, nil)
        }
        if p.terminationStatus == 1 || p.terminationStatus == 0 {
            return (nil, nil)
        }
        return (nil, "owner-conflict probe failed (lsof exit \(p.terminationStatus)); refusing")
    }

    /// Recursively scan `rawPath` without following symlinks and without
    /// crossing devices. Records errors so callers fail closed. Device identity
    /// is probed per entry via MountGuard; unknown identity refuses (fail-closed).
    static func scanTree(_ rawPath: String, expectedDev: UInt64, into acc: inout (bytes: UInt64, files: UInt64), scanError: inout String?, recheck: Bool = false) {
        let p = ScourPaths.normalize(rawPath)
        guard let st = ScourPaths.lstat(p) else {
            scanError = "cannot stat \(p)"
            return
        }
        guard let dev = MountGuard.deviceProbe(p, recheck: recheck).dev else {
            scanError = "cannot determine filesystem device identity for \(p); refusing (fail-closed)"
            return
        }
        if dev != expectedDev {
            scanError = "crosses mount point at \(p); refusing"
            return
        }
        let mode = st.st_mode & S_IFMT
        if mode != S_IFDIR {
            // Regular files, symlinks, and special entries are counted as
            // allocated blocks; symlinks are not followed.
            acc.bytes += UInt64(st.st_blocks) * 512
            acc.files += 1
            return
        }
        let entries: [String]
        do {
            entries = try FileManager.default.contentsOfDirectory(atPath: p)
        } catch let e {
            scanError = "cannot read directory \(p): \(e.localizedDescription)"
            return
        }
        for name in entries {
            scanTree(p == "/" ? "/" + name : p + "/" + name, expectedDev: expectedDev, into: &acc, scanError: &scanError, recheck: recheck)
            if scanError != nil { return }
        }
    }

    static func preflight(target: String, home: String, config: ScourConfig, probeOwner: Bool, recheck: Bool = false) -> OptimizePreflight {
        let normHome = ScourPaths.normalize(home)
        let p = ScourPaths.normalize(target)
        let cachesBase = ScourPaths.normalize(normHome + "/Library/Caches")
        func fail(_ reason: String, exists: Bool = true, probeFailed: Bool = false) -> OptimizePreflight {
            OptimizePreflight(safe: false, reason: reason, exists: exists, isDirectory: false, bytes: 0, fileCount: 0, probeFailed: probeFailed)
        }
        guard normHome != "/", p != "/" else {
            return fail("refusing to target filesystem root", exists: true)
        }
        guard ScourPaths.isInside(child: p, parent: cachesBase), p != cachesBase else {
            return fail("target is outside the fixed user cache root \(cachesBase); failing closed")
        }
        guard let homeStat = ScourPaths.lstat(normHome), (homeStat.st_mode & S_IFMT) == S_IFDIR else {
            return fail("home directory is missing or not a directory; failing closed", exists: false)
        }
        if ScourPaths.isSymlink(normHome) {
            return fail("home directory is a symlink; refusing to traverse", exists: true)
        }
        if MountGuard.isCoreDevicePath(p, home: normHome) {
            return fail("\(MountGuard.coreDeviceReason) — refusing to target CoreDevice", exists: ScourPaths.exists(p))
        }
        guard let homeDev = MountGuard.deviceProbe(normHome, recheck: recheck).dev else {
            return fail("home filesystem device identity could not be determined; failing closed", exists: true)
        }
        // Protected config paths: never touch a protected path or anything
        // inside/containing one.
        for prot in config.protectedPaths {
            let pr = ScourPaths.normalize(prot)
            if ScourPaths.isInside(child: p, parent: pr) {
                return fail("protected by config rule \(pr)", exists: ScourPaths.exists(p))
            }
            if ScourPaths.isInside(child: pr, parent: p) {
                return fail("contains protected path \(pr)", exists: ScourPaths.exists(p))
            }
        }
        // Walk ancestors starting at $HOME; a symlinked component is never
        // traversed. Missing ancestors mean the target is simply absent.
        let relativeStr = String(p.dropFirst(normHome.count + (normHome == "/" ? 0 : 1)))
        let relative = relativeStr.split(separator: "/").map(String.init)
        var current = normHome
        for (idx, comp) in relative.enumerated() {
            current = current == "/" ? "/" + comp : current + "/" + comp
            guard let st = ScourPaths.lstat(current) else {
                if idx < relative.count {
                    return fail("not present; nothing to do", exists: false)
                }
                return fail("not present; nothing to do", exists: false)
            }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK {
                return fail("path component \(current) is a symlink; refusing to traverse", exists: true)
            }
            if MountGuard.isCoreDevicePath(current, home: normHome) {
                return fail("\(MountGuard.coreDeviceReason) — refusing to target CoreDevice", exists: true)
            }
            if idx < relative.count - 1 {
                guard mode == S_IFDIR else {
                    return fail("path ancestor \(current) is not a directory; refusing", exists: false)
                }
                guard let dev = MountGuard.deviceProbe(current, recheck: recheck).dev else {
                    return fail("cannot determine filesystem device identity for \(current); refusing (fail-closed)", exists: true)
                }
                if dev != homeDev {
                    return fail("path ancestor \(current) crosses a mount point; refusing", exists: true)
                }
                continue
            }
            // Final component.
            if mode != S_IFDIR {
                return fail("target is not a directory; refusing", exists: true)
            }
            guard let dev = MountGuard.deviceProbe(current, recheck: recheck).dev else {
                return fail("cannot determine filesystem device identity for \(current); refusing (fail-closed)", exists: true)
            }
            if dev != homeDev {
                return fail("target crosses a mount point; refusing", exists: true)
            }
            if probeOwner {
                let owner = openOwnerProbe(path: current)
                if let pidInfo = owner.conflict {
                    return fail("target is in use by running process(es) \(pidInfo); refusing", exists: true)
                }
                if let perr = owner.error {
                    return fail(perr, exists: true, probeFailed: true)
                }
            }
            var acc: (bytes: UInt64, files: UInt64) = (0, 0)
            var treeError: String? = nil
            scanTree(current, expectedDev: homeDev, into: &acc, scanError: &treeError, recheck: recheck)
            if let treeError {
                return fail("unsafe to remove: \(treeError)", exists: true, probeFailed: true)
            }
            return OptimizePreflight(
                safe: true, reason: "user cache directory; removable with --apply",
                exists: true, isDirectory: true, bytes: acc.bytes, fileCount: acc.files, probeFailed: false
            )
        }
        return fail("not present; nothing to do", exists: false)
    }

    /// Delete a tree rooted at `path` without following symlinks. Re-probes
    /// device identity immediately before removing every entry (`recheck`
    /// seam aware); unknown identity or a different device refuses.
    static func removeTreeNoFollow(_ path: String, expectedDev: UInt64, recheck: Bool = true) throws {
        let p = ScourPaths.normalize(path)
        guard let st = ScourPaths.lstat(p) else { return }
        guard let dev = MountGuard.deviceProbe(p, recheck: recheck).dev else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO), userInfo: [NSLocalizedDescriptionKey: "cannot determine filesystem device identity at \(p); refusing (fail-closed)"])
        }
        if dev != expectedDev {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EXDEV), userInfo: [NSLocalizedDescriptionKey: "refusing to cross mount point at \(p)"])
        }
        let mode = st.st_mode & S_IFMT
        if mode == S_IFLNK {
            if Darwin.unlink(p) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "unlink failed for \(p): \(String(cString: strerror(errno)))"])
            }
            return
        }
        if mode != S_IFDIR {
            if Darwin.unlink(p) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "unlink failed for \(p): \(String(cString: strerror(errno)))"])
            }
            return
        }
        let entries = try FileManager.default.contentsOfDirectory(atPath: p)
        for name in entries {
            try removeTreeNoFollow(p == "/" ? "/" + name : p + "/" + name, expectedDev: expectedDev, recheck: recheck)
        }
        if Darwin.rmdir(p) != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "rmdir failed for \(p): \(String(cString: strerror(errno)))"])
        }
    }

    static func optimizeJSON(
        task: OptimizeTask, mode: String, results: [OptimizeTargetResult], errors: [ScourErrorEntry]
    ) -> String {
        let sorted = results.sorted { Array($0.path.utf8).lexicographicallyPrecedes(Array($1.path.utf8)) }
        let totalBytes = sorted.filter { $0.action == "would_remove" || $0.action == "removed" }.reduce(UInt64(0)) { $0 + $1.bytes }
        let freed = sorted.filter { $0.deleted }.reduce(UInt64(0)) { $0 + $1.bytes }
        var lines: [String] = []
        lines.append("{")
        lines.append("  \"schema_version\": 1,")
        lines.append("  \"tool\": { \"name\": \"scour\", \"version\": \"0.1.0\", \"implementation\": \"swift-cpp\" },")
        lines.append("  \"command\": \"optimize\",")
        lines.append("  \"task\": \(JSONOut.escape(task.rawValue)),")
        lines.append("  \"mode\": \(JSONOut.escape(mode)),")
        lines.append("  \"generated_at\": \(JSONOut.escape(JSONOut.nowRFC3339())),")
        lines.append("  \"description\": \(JSONOut.escape(task.description)),")
        lines.append("  \"useful_when\": \(JSONOut.escape(task.usefulWhen)),")
        lines.append("  \"risk\": \(JSONOut.escape(task.risk)),")
        lines.append("  \"requires_privilege\": \(task.requiresPrivilege ? "true" : "false"),")
        lines.append("  \"report_only\": \(task.reportOnly ? "true" : "false"),")
        if let cmd = task.manualCommand {
            lines.append("  \"manual_command\": \(JSONOut.escape(cmd)),")
        } else {
            lines.append("  \"manual_command\": null,")
        }
        lines.append("  \"targets\": [")
        for (idx, r) in sorted.enumerated() {
            var s = "    { \"path\": \(JSONOut.escape(r.path)), \"action\": \(JSONOut.escape(r.action)), \"safe\": \(r.safe ? "true" : "false"), \"reason\": \(JSONOut.escape(r.reason)), \"exists\": \(r.exists ? "true" : "false"), \"bytes\": \(r.bytes), \"file_count\": \(r.fileCount), \"deleted\": \(r.deleted ? "true" : "false") }"
            if idx < sorted.count - 1 { s += "," }
            lines.append(s)
        }
        lines.append("  ],")
        lines.append("  \"summary\": { \"target_count\": \(sorted.count), \"total_bytes\": \(totalBytes), \"freed_bytes\": \(freed) },")
        let errParts = errors.map { e in "{\"path\": \(JSONOut.escape(e.path)), \"message\": \(JSONOut.escape(e.message))}" }
        lines.append("  \"errors\": [\(errParts.joined(separator: ", "))]")
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    static func run(taskName: String, json: Bool, apply: Bool, config: ScourConfig) -> Int32 {
        guard let task = OptimizeTask(rawValue: taskName) else {
            FileHandle.standardError.write(Data("scour: unknown optimize task '\(taskName)'\n".utf8))
            return 2
        }
        let mode = apply ? "apply" : "dry-run"
        let home = ScourPaths.home()
        var results: [OptimizeTargetResult] = []
        var errors: [ScourErrorEntry] = []

        if task.reportOnly {
            // Report-only: never execute system tools, never invoke sudo,
            // nothing is mutated even with --apply. Targets stay empty;
            // `manual_command` carries the command the user may run.
        } else {
            for components in task.relativeTargets {
                let target = ScourPaths.normalize(home + "/" + components.joined(separator: "/"))
                let pre = preflight(target: target, home: home, config: config, probeOwner: true)
                if pre.probeFailed {
                    errors.append(ScourErrorEntry(path: target, message: pre.reason))
                }
                if !pre.exists {
                    results.append(OptimizeTargetResult(
                        path: target, action: "absent", safe: true, reason: pre.reason,
                        exists: false, bytes: 0, fileCount: 0, deleted: false
                    ))
                    continue
                }
                if !pre.safe {
                    results.append(OptimizeTargetResult(
                        path: target, action: "skipped", safe: false, reason: pre.reason,
                        exists: true, bytes: 0, fileCount: 0, deleted: false
                    ))
                    continue
                }
                if !apply {
                    results.append(OptimizeTargetResult(
                        path: target, action: "would_remove", safe: true, reason: pre.reason,
                        exists: true, bytes: pre.bytes, fileCount: pre.fileCount, deleted: false
                    ))
                    continue
                }
                // Apply: re-check every guard immediately before deletion,
                // then remove without following symlinks.
                let recheck = preflight(target: target, home: home, config: config, probeOwner: true, recheck: true)
                if recheck.probeFailed {
                    errors.append(ScourErrorEntry(path: target, message: recheck.reason))
                }
                guard recheck.safe, recheck.exists else {
                    if recheck.exists && recheck.reason != "not present; nothing to do" {
                        errors.append(ScourErrorEntry(path: target, message: "skipped at deletion time: \(recheck.reason)"))
                    }
                    results.append(OptimizeTargetResult(
                        path: target, action: "skipped", safe: false,
                        reason: "re-check refused: \(recheck.reason)",
                        exists: recheck.exists, bytes: 0, fileCount: 0, deleted: false
                    ))
                    continue
                }
                guard let homeDev = MountGuard.deviceProbe(ScourPaths.normalize(home), recheck: true).dev else {
                    errors.append(ScourErrorEntry(path: target, message: "home filesystem device identity unavailable before deletion"))
                    results.append(OptimizeTargetResult(
                        path: target, action: "failed", safe: true, reason: "home filesystem device identity unavailable before deletion; failing closed",
                        exists: true, bytes: 0, fileCount: 0, deleted: false
                    ))
                    continue
                }
                do {
                    try removeTreeNoFollow(target, expectedDev: homeDev, recheck: true)
                    if ScourPaths.exists(target) {
                        let msg = "delete failed: target still exists after removal attempt"
                        errors.append(ScourErrorEntry(path: target, message: msg))
                        results.append(OptimizeTargetResult(
                            path: target, action: "failed", safe: true, reason: msg,
                            exists: true, bytes: recheck.bytes, fileCount: recheck.fileCount, deleted: false
                        ))
                    } else {
                        results.append(OptimizeTargetResult(
                            path: target, action: "removed", safe: true, reason: "removed user cache directory",
                            exists: false, bytes: recheck.bytes, fileCount: recheck.fileCount, deleted: true
                        ))
                    }
                } catch {
                    let msg = "delete failed: \(error.localizedDescription)"
                    errors.append(ScourErrorEntry(path: target, message: msg))
                    results.append(OptimizeTargetResult(
                        path: target, action: "failed", safe: true, reason: msg,
                        exists: ScourPaths.exists(target), bytes: recheck.bytes, fileCount: recheck.fileCount, deleted: false
                    ))
                }
            }
        }

        if json {
            print(optimizeJSON(task: task, mode: mode, results: results, errors: errors))
        } else {
            print("scour optimize \(task.rawValue) (\(mode))")
            print("  what: \(task.description)")
            print("  useful when: \(task.usefulWhen)")
            print("  risk: \(task.risk)")
            if task.reportOnly {
                print("  report-only: \(task.requiresPrivilege ? "requires privilege; no sudo is ever invoked" : "system-managed; not executed by scour")")
                if let cmd = task.manualCommand { print("  manual command (not run): \(cmd)") }
            }
            for r in results.sorted(by: { Array($0.path.utf8).lexicographicallyPrecedes(Array($1.path.utf8)) }) {
                let mark = r.action == "skipped" || r.action == "failed" ? "unsafe" : "ok    "
                print("\(mark) \(r.action)\t\(r.path)\t\(r.reason)")
            }
            let total = results.filter { $0.action == "would_remove" || $0.action == "removed" }.reduce(UInt64(0)) { $0 + $1.bytes }
            let freed = results.filter { $0.deleted }.reduce(UInt64(0)) { $0 + $1.bytes }
            print("\(results.count) targets, \(HumanFormat.bytes(total)) total, \(HumanFormat.bytes(freed)) freed")
            for e in errors { print("error: \(e.path): \(e.message)") }
        }
        return errors.isEmpty ? 0 : 1
    }
}
