import Foundation

/// Opt-in NDJSON progress stream (`--progress`) on stderr (SPEC
/// "Progress stream"). Stdout is never touched, so `scan --json`
/// consumers are unaffected; without the flag every method is a no-op.
///
/// Thread safety: the C++ walker invokes progress callbacks from its
/// worker threads, so all state is behind one lock and each event line
/// is written atomically under that lock.
final class ProgressReporter: @unchecked Sendable {
    let enabled: Bool
    let command: String
    let mode: String

    private let lock = NSLock()
    private var itemsScanned = 0
    private var bytesFound: UInt64 = 0
    private var lastEmit = Date.distantPast
    private var totalCandidates: Int? = nil
    private var deleteTotal: Int? = nil
    private var deleteProcessed = 0

    /// Minimum interval between periodic emits (phase transitions,
    /// per-item events, and the terminal event always emit).
    static let minEmitInterval: TimeInterval = 0.05

    init(enabled: Bool, command: String, mode: String) {
        self.enabled = enabled
        self.command = command
        self.mode = mode
    }

    // MARK: - counters

    func setTotalCandidates(_ n: Int) {
        lock.lock(); totalCandidates = n; lock.unlock()
    }

    func setDeleteTotal(_ n: Int) {
        lock.lock(); deleteTotal = n; lock.unlock()
    }

    /// One candidate finished processing. `countedBytes` is added to
    /// `bytes_found` only for non-contained candidates that will appear
    /// in the final item list, keeping the counter monotonic and equal
    /// to `summary.total_bytes` on the terminal event.
    func noteScanned(countedBytes: UInt64 = 0, currentPath: String?) {
        guard enabled else { return }
        lock.lock()
        itemsScanned += 1
        bytesFound += countedBytes
        emitLocked(event: "progress", phase: "size", currentPath: currentPath, percent: scanPercentLocked(), extra: nil, force: false)
        lock.unlock()
    }

    /// Discovery-phase heartbeat. `currentPath` must already be coarse
    /// (a scan root), never a deep per-directory path.
    func noteDiscovery(currentPath: String?) {
        guard enabled else { return }
        lock.lock()
        emitLocked(event: "progress", phase: "discover", currentPath: currentPath, percent: scanPercentLocked(), extra: nil, force: false)
        lock.unlock()
    }

    /// Phase-transition heartbeat (always emits when enabled).
    func phaseProgress(_ phase: String, currentPath: String?) {
        guard enabled else { return }
        lock.lock()
        emitLocked(event: "progress", phase: phase, currentPath: currentPath, percent: scanPercentLocked(), extra: nil, force: true)
        lock.unlock()
    }

    /// Walker callback: a single candidate is mid-walk. `bytes_found`
    /// stays at completed-candidates-only (per SPEC); the in-flight
    /// candidate's partial totals ride in `current_bytes`/`current_files`.
    func walkerProgress(coarsePath: String, currentBytes: UInt64, currentFiles: UInt64) {
        guard enabled else { return }
        lock.lock()
        let extra = ", \"current_bytes\": \(currentBytes), \"current_files\": \(currentFiles)"
        emitLocked(event: "progress", phase: "size", currentPath: coarsePath, percent: scanPercentLocked(), extra: extra, force: false)
        lock.unlock()
    }

    func errorEvent(path: String, message: String, phase: String) {
        guard enabled else { return }
        lock.lock()
        let extra = ", \"path\": \(JSONOut.escape(path)), \"message\": \(JSONOut.escape(message))"
        emitLocked(event: "error", phase: phase, currentPath: nil, percent: scanPercentLocked(), extra: extra, force: true)
        lock.unlock()
    }

    // MARK: - deletion events (apply mode)

    func itemDeleteStarted(_ item: Item) {
        guard enabled else { return }
        lock.lock()
        emitLocked(event: "item_delete_started", phase: "delete", currentPath: ScourPaths.parent(of: item.path), percent: deletePercentLocked(), extra: itemFieldsLocked(item, verdict: "deleting", bytesFreed: nil, reason: nil), force: true)
        lock.unlock()
    }

    func itemDeleted(_ item: Item, bytesFreed: UInt64) {
        guard enabled else { return }
        lock.lock()
        deleteProcessed += 1
        emitLocked(event: "item_deleted", phase: "delete", currentPath: ScourPaths.parent(of: item.path), percent: deletePercentLocked(), extra: itemFieldsLocked(item, verdict: "deleted", bytesFreed: bytesFreed, reason: nil), force: true)
        lock.unlock()
    }

    func itemTrashed(_ item: Item, bytesTrashed: UInt64, trashPath: String?) {
        guard enabled else { return }
        lock.lock()
        deleteProcessed += 1
        emitLocked(event: "item_trashed", phase: "delete", currentPath: ScourPaths.parent(of: item.path), percent: deletePercentLocked(), extra: itemFieldsLocked(item, verdict: "trashed", bytesFreed: 0, bytesTrashed: bytesTrashed, trashPath: trashPath, reason: nil), force: true)
        lock.unlock()
    }

    func itemDeleteFailed(_ item: Item, reason: String) {
        guard enabled else { return }
        lock.lock()
        deleteProcessed += 1
        emitLocked(event: "item_delete_failed", phase: "delete", currentPath: ScourPaths.parent(of: item.path), percent: deletePercentLocked(), extra: itemFieldsLocked(item, verdict: "failed", bytesFreed: 0, reason: reason), force: true)
        lock.unlock()
    }

    func itemSkippedUnsafe(itemPath: String, category: Category?, bytes: UInt64, reason: String) {
        guard enabled else { return }
        lock.lock()
        deleteProcessed += 1
        let cat = category.map { JSONOut.escape($0.rawValue) } ?? "null"
        let extra = ", \"path\": \(JSONOut.escape(itemPath)), \"category\": \(cat), \"bytes\": \(bytes), \"bytes_freed\": 0, \"verdict\": \"skipped_unsafe\", \"reason\": \(JSONOut.escape(reason))"
        emitLocked(event: "item_skipped_unsafe", phase: "delete", currentPath: ScourPaths.parent(of: itemPath), percent: deletePercentLocked(), extra: extra, force: true)
        lock.unlock()
    }

    func itemSkippedUnsafe(_ item: Item, reason: String) {
        itemSkippedUnsafe(itemPath: item.path, category: item.category, bytes: item.bytes, reason: reason)
    }

    // MARK: - terminal

    /// Terminal event. Totals are recomputed from the final item list by
    /// the same rules as the JSON summary, so they cannot drift apart.
    func finish(items: [Item], deletedCount: Int) {
        guard enabled else { return }
        let s = JSONOut.summaryCounts(items)
        lock.lock()
        var extra = ", \"item_count\": \(items.count), \"total_bytes\": \(s.total), \"reclaimable_bytes\": \(s.reclaimable), \"skipped_bytes\": \(s.skipped), \"freed_bytes\": \(s.freed), \"trashed_bytes\": \(s.trashed)"
        if mode == "apply" {
            extra += ", \"deleted_count\": \(deletedCount), \"trashed_count\": \(items.filter { $0.disposition == "trashed" }.count)"
        }
        let event = mode == "apply" ? "clean_completed" : "done"
        // Terminal snapshot: bytes_found must equal summary.total_bytes.
        let savedBytes = bytesFound
        bytesFound = s.total
        emitLocked(event: event, phase: "done", currentPath: nil, percent: 100, extra: extra, force: true)
        bytesFound = savedBytes
        lock.unlock()
    }

    // MARK: - internals (lock held)

    private func scanPercentLocked() -> Double? {
        guard let total = totalCandidates, total > 0 else { return nil }
        return min(100, Double(itemsScanned) / Double(total) * 100)
    }

    private func deletePercentLocked() -> Double? {
        guard let total = deleteTotal, total > 0 else { return nil }
        return min(100, Double(deleteProcessed) / Double(total) * 100)
    }

    private func itemFieldsLocked(_ item: Item, verdict: String, bytesFreed: UInt64?, bytesTrashed: UInt64? = nil, trashPath: String? = nil, reason: String?) -> String {
        var extra = ", \"path\": \(JSONOut.escape(item.path)), \"category\": \(JSONOut.escape(item.category.rawValue)), \"bytes\": \(item.bytes), \"verdict\": \(JSONOut.escape(verdict))"
        if let bytesFreed { extra += ", \"bytes_freed\": \(bytesFreed)" }
        if let bytesTrashed { extra += ", \"bytes_trashed\": \(bytesTrashed)" }
        if let trashPath { extra += ", \"trash_path\": \(JSONOut.escape(trashPath))" }
        if let reason { extra += ", \"reason\": \(JSONOut.escape(reason))" }
        return extra
    }

    private func formatPercent(_ p: Double?) -> String {
        guard let p else { return "null" }
        if p.truncatingRemainder(dividingBy: 1) == 0 { return String(Int(p)) }
        var s = String(format: "%.2f", p)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    /// Caller must hold `lock`. Writes one NDJSON line to stderr.
    private func emitLocked(event: String, phase: String, currentPath: String?, percent: Double?, extra: String?, force: Bool) {
        let now = Date()
        if !force, now.timeIntervalSince(lastEmit) < Self.minEmitInterval { return }
        lastEmit = now
        let pathField = currentPath.map { JSONOut.escape($0) } ?? "null"
        var line = "{\"schema_version\": 1, \"event\": \(JSONOut.escape(event)), \"command\": \(JSONOut.escape(command)), \"mode\": \(JSONOut.escape(mode)), \"phase\": \(JSONOut.escape(phase)), \"items_scanned\": \(itemsScanned), \"bytes_found\": \(bytesFound), \"current_path\": \(pathField), \"percent\": \(formatPercent(percent))"
        if let extra { line += extra }
        line += "}\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}
