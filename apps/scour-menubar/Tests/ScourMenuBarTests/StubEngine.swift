import Foundation
@testable import ScourMenuBar

/// Writes a mock `scour` engine (Python) implementing just enough of
/// the v1.2 contract for app tests: `--version`, `--help`, `doctor`,
/// `scan`, `clean` (dry-run + apply) with `--progress` NDJSON on
/// stderr and JSON on stdout. Every invocation is logged as JSON
/// lines (argv + parsed selection file) so tests can prove the app
/// never reaches `--apply` except through preview + confirm.
struct StubEngine {
    var url: URL
    var logURL: URL

    static let cannedItemsJSON = """
    [
      {"path": "/Users/test/Developer/clean-swift/.build", "category": "swift-build", "bytes": 4096, "file_count": 10, "age_days": 40, "safe": true, "reason": "SwiftPM build directory; regenerated on next build", "scope": "root"},
      {"path": "/Users/test/Developer/node-app/node_modules", "category": "node-modules", "bytes": 2048, "file_count": 5, "age_days": 40, "safe": true, "reason": "node_modules directory; restored by package manager", "scope": "root"},
      {"path": "/Users/test/Developer/dirty-swift/.build", "category": "swift-build", "bytes": 1024, "file_count": 3, "age_days": 40, "safe": false, "reason": "git working tree is dirty", "scope": "root"},
      {"path": "/Users/test/Developer/measure/.build", "category": "swift-build", "bytes": 512, "file_count": 2, "age_days": 40, "safe": false, "reason": "protected by config rule /Users/test/Developer/measure", "scope": "root"}
    ]
    """

    static func make(in dir: URL, schema: Int = 1, helpCaps: Bool = true, sleepOnScan: Bool = false, itemsJSON: String = StubEngine.cannedItemsJSON) throws -> StubEngine {
        let logURL = dir.appendingPathComponent("stub-log.jsonl")
        let url = dir.appendingPathComponent("scour")
        var script = stubScript
        script = script.replacingOccurrences(of: "__SCHEMA__", with: "\(schema)")
        script = script.replacingOccurrences(of: "__HELP_CAPS__", with: helpCaps ? "True" : "False")
        script = script.replacingOccurrences(of: "__SLEEP_SCAN__", with: sleepOnScan ? "True" : "False")
        script = script.replacingOccurrences(of: "__LOG_PATH__", with: "\"\(logURL.path)\"")
        script = script.replacingOccurrences(of: "__ITEMS_JSON__", with: itemsJSON)
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return StubEngine(url: url, logURL: logURL)
    }

    func logEntries() -> [[String: Any]] {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return [] }
        return text.components(separatedBy: "\n").compactMap { line in
            guard !line.isEmpty, let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return obj
        }
    }

    func argvLines() -> [[String]] {
        logEntries().compactMap { ($0["argv"] as? [Any])?.map { "\($0)" } }
    }

    func sawApply() -> Bool {
        argvLines().contains { $0.contains("--apply") }
    }

    func applyCount() -> Int {
        argvLines().filter { $0.contains("--apply") }.count
    }

    static let stubScript = """
    #!/usr/bin/env python3
    import json, os, sys, time
    SCHEMA = __SCHEMA__
    HELP_CAPS = __HELP_CAPS__
    SLEEP_SCAN = __SLEEP_SCAN__
    LOG_PATH = __LOG_PATH__
    ITEMS = json.loads('''__ITEMS_JSON__''')

    def log(obj):
        try:
            with open(LOG_PATH, 'a') as fh:
                fh.write(json.dumps(obj) + '\\n')
        except OSError:
            pass

    def emit(obj):
        sys.stderr.write(json.dumps(obj) + '\\n')
        sys.stderr.flush()

    def envelope(command, mode, phase, scanned, found, path, percent):
        return {"schema_version": SCHEMA, "event": "progress", "command": command,
                "mode": mode, "phase": phase, "items_scanned": scanned,
                "bytes_found": found, "current_path": path, "percent": percent}

    def summary(items, freed=0):
        counted = [i for i in items if "contained_by" not in i]
        total = sum(i["bytes"] for i in counted)
        rec = sum(i["bytes"] for i in counted if i["safe"])
        by_cat = {}
        for i in counted:
            e = by_cat.setdefault(i["category"], {"item_count": 0, "bytes": 0})
            e["item_count"] += 1
            e["bytes"] += i["bytes"]
        return {"item_count": len(items), "total_bytes": total, "reclaimable_bytes": rec,
                "skipped_bytes": total - rec, "freed_bytes": freed,
                "by_category": by_cat, "by_scope": {"root": {"item_count": len(counted), "bytes": total}}}

    def result_json(command, mode, items, freed=0, errors=None):
        return {"schema_version": SCHEMA,
                "tool": {"name": "scour", "version": "0.1.0", "implementation": "swift-cpp"},
                "command": command, "mode": mode, "generated_at": "2026-12-12T00:00:00Z",
                "roots": ["/Users/test/Developer"],
                "filters": {"categories": ["swift-build", "node-modules"], "older_than_days": 0, "include_global_caches": False},
                "summary": summary(items, freed), "items": items, "errors": errors or []}

    def load_selection(argv):
        if "--selection-file" in argv:
            p = argv[argv.index("--selection-file") + 1]
            with open(p) as fh:
                return json.load(fh)
        return None

    def main():
        argv = sys.argv[1:]
        if "--version" in argv:
            print("scour 0.1.0")
            return 0
        if "--help" in argv or "-h" in argv or "help" in argv:
            text = "scour scan [--json] [--progress] | scour clean [--json] [--apply] [--selection-file <path>] [--path <path>]"
            if not HELP_CAPS:
                text = "scour scan [--json]"
            print(text)
            return 0
        sel = None
        try:
            sel = load_selection(argv)
        except Exception as e:
            log({"argv": argv, "selection_error": str(e)})
            print("scour: invalid selection file: " + str(e), file=sys.stderr)
            return 2
        log({"argv": argv, "selection": sel})
        if argv and argv[0] == "doctor":
            doc = {"schema_version": SCHEMA,
                   "tool": {"name": "scour", "version": "0.1.0", "implementation": "swift-cpp"},
                   "command": "doctor", "generated_at": "2026-12-12T00:00:00Z",
                   "checks": [
                       {"name": "config", "status": "warn", "detail": "no config; WARNING: protected list is empty"},
                       {"name": "git", "status": "ok", "detail": "git version 2.0 found"},
                       {"name": "full-disk-access", "status": "warn", "detail": "some Library paths unreadable (shallow check)"},
                       {"name": "disk-free", "status": "ok", "detail": "52 GB free"}],
                   "errors": []}
            print(json.dumps(doc))
            return 0
        if argv and argv[0] == "scan":
            if SLEEP_SCAN:
                pidfile = os.environ.get("SCOUR_STUB_PIDFILE")
                if pidfile:
                    with open(pidfile, "w") as fh:
                        fh.write(str(os.getpid()))
                emit(envelope("scan", "report", "size", 1, 0, "/Users/test/Developer", 25.0))
                time.sleep(30)
                return 0
            if "--progress" in argv:
                emit(envelope("scan", "report", "discover", 0, 0, "/Users/test/Developer", None))
                emit(envelope("scan", "report", "size", 4, 7680, "/Users/test/Developer/clean-swift", 100))
                s = summary(ITEMS)
                term = envelope("scan", "report", "done", 4, s["total_bytes"], None, 100)
                term["event"] = "done"
                term.update({"item_count": s["item_count"], "total_bytes": s["total_bytes"],
                             "reclaimable_bytes": s["reclaimable_bytes"], "skipped_bytes": s["skipped_bytes"],
                             "freed_bytes": 0})
                emit(term)
            print(json.dumps(result_json("scan", "report", [dict(i) for i in ITEMS])))
            return 0
        if argv and argv[0] == "clean":
            apply_mode = "--apply" in argv
            mode = "apply" if apply_mode else "dry-run"
            sel_paths = None if sel is None else sel.get("paths", [])
            items_out = []
            errors = []
            freed = 0
            deleted = []
            skipped = []
            for item in ITEMS:
                it = dict(item)
                selected = sel_paths is None or item["path"] in sel_paths
                if sel_paths is not None:
                    it["selected"] = selected
                if apply_mode:
                    if sel_paths is not None and not selected:
                        it["deleted"] = False
                    elif not item["safe"]:
                        it["deleted"] = False
                        if sel_paths is not None and selected:
                            skipped.append(item)
                            errors.append({"path": item["path"], "message": "selected item refused (unsafe): " + item["reason"]})
                    else:
                        it["deleted"] = True
                        freed += item["bytes"]
                        deleted.append(item)
                items_out.append(it)
            if sel_paths is not None:
                known = set(i["path"] for i in ITEMS)
                for p in sel_paths:
                    if p not in known:
                        errors.append({"path": p, "message": "selected path was not discovered"})
                        skipped.append({"path": p, "category": None, "bytes": 0, "reason": "unknown"})
            if "--progress" in argv:
                emit(envelope("clean", mode, "discover", 0, 0, "/Users/test/Developer", None))
                emit(envelope("clean", mode, "size", 4, 7680, "/Users/test/Developer", 100))
                total_sel = max(1, len(deleted) + len(skipped))
                n = 0
                for item in deleted:
                    ev = envelope("clean", mode, "delete", 4, 7680, "/Users/test/Developer", 0)
                    ev.update({"event": "item_delete_started", "path": item["path"], "category": item["category"],
                               "bytes": item["bytes"], "verdict": "deleting"})
                    emit(ev)
                    n += 1
                    ev = envelope("clean", mode, "delete", 4, 7680, "/Users/test/Developer", 100.0 * n / total_sel)
                    ev.update({"event": "item_deleted", "path": item["path"], "category": item["category"],
                               "bytes": item["bytes"], "bytes_freed": item["bytes"], "verdict": "deleted"})
                    emit(ev)
                for item in skipped:
                    n += 1
                    ev = envelope("clean", mode, "delete", 4, 7680, "/Users/test/Developer", 100.0 * n / total_sel)
                    ev.update({"event": "item_skipped_unsafe", "path": item["path"], "category": item.get("category"),
                               "bytes": item.get("bytes", 0), "bytes_freed": 0, "verdict": "skipped_unsafe",
                               "reason": item.get("reason", "unknown")})
                    emit(ev)
                s = summary(items_out, freed if apply_mode else 0)
                term = envelope("clean", mode, "done", 4, s["total_bytes"], None, 100)
                term["event"] = "clean_completed" if apply_mode else "done"
                term.update({"item_count": s["item_count"], "total_bytes": s["total_bytes"],
                             "reclaimable_bytes": s["reclaimable_bytes"], "skipped_bytes": s["skipped_bytes"],
                             "freed_bytes": s["freed_bytes"]})
                if apply_mode:
                    term["deleted_count"] = len(deleted)
                emit(term)
            print(json.dumps(result_json("clean", mode, items_out, freed if apply_mode else 0, errors)))
            return 1 if (apply_mode and errors) else 0
        print("scour: unknown command", file=sys.stderr)
        return 2

    sys.exit(main())
    """

    static func makeTempDir(testName: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("scour-menubar-tests-\(testName)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

final class FakeNotifier: CleanNotifier, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [UInt64] = []

    var notifications: [UInt64] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    private func record(_ freedBytes: UInt64) {
        lock.lock(); recorded.append(freedBytes); lock.unlock()
    }

    func notifyCleanCompleted(freedBytes: UInt64) async {
        record(freedBytes)
    }
}

final class EventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ProgressEvent] = []

    var events: [ProgressEvent] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    func append(_ e: ProgressEvent) {
        lock.lock(); recorded.append(e); lock.unlock()
    }
}
