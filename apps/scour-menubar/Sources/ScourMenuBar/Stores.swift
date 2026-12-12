import Foundation

/// App-local storage under `~/Library/Application Support/ScourMenuBar`
/// (injectable root for tests). Holds: the clean audit log (JSONL,
/// append-only), the last-scan summary (so the status item still shows
/// the reclaimable total after relaunch), and the selection files
/// handed to the engine (kept as auditable artifacts).
struct AppPaths {
    var supportDir: URL

    static func defaultSupportDir() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("ScourMenuBar", isDirectory: true)
    }

    var auditFile: URL { supportDir.appendingPathComponent("audit.jsonl") }
    var lastScanFile: URL { supportDir.appendingPathComponent("last-scan.json") }
    var selectionsDir: URL { supportDir.appendingPathComponent("selections", isDirectory: true) }

    func ensureSupportDir() throws {
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
    }
}

struct AuditItem: Codable, Identifiable, Hashable {
    var path: String
    var category: String?
    var bytes: UInt64
    var bytesFreed: UInt64
    var verdict: String
    var reason: String?

    var id: String { path + "|" + verdict }

    enum CodingKeys: String, CodingKey {
        case path, category, bytes, verdict, reason
        case bytesFreed = "bytes_freed"
    }
}

struct AuditEntry: Codable, Identifiable, Hashable {
    var id: String
    var timestamp: String
    var partial: Bool
    var freedBytes: UInt64
    var deleted: [AuditItem]
    var failed: [AuditItem]
    var skipped: [AuditItem]

    var totalResolved: Int { deleted.count + failed.count + skipped.count }

    enum CodingKeys: String, CodingKey {
        case id, timestamp, partial, deleted, failed, skipped
        case freedBytes = "freed_bytes"
    }
}

/// Append-only JSONL audit log. Corrupt lines are skipped on load
/// (a torn final write must not brick the history). Writes only ever
/// append; nothing here can delete audit data.
struct AuditStore {
    var paths: AppPaths

    func loadEntries() -> [AuditEntry] {
        guard let text = try? String(contentsOf: paths.auditFile, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        return text.components(separatedBy: "\n").compactMap { line in
            guard !line.isEmpty, let data = line.data(using: .utf8) else { return nil }
            return try? decoder.decode(AuditEntry.self, from: data)
        }
    }

    func append(_ entry: AuditEntry) throws {
        try paths.ensureSupportDir()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(entry)
        var line = data
        line.append(0x0A)
        if FileManager.default.fileExists(atPath: paths.auditFile.path) {
            let handle = try FileHandle(forWritingTo: paths.auditFile)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: paths.auditFile)
        }
    }

    /// Write a selection file for one clean and return its URL. Files
    /// are kept (timestamped) as the auditable record of the request.
    func writeSelectionFile(spec: SelectionFileSpec, timestamp: String) throws -> URL {
        try FileManager.default.createDirectory(at: paths.selectionsDir, withIntermediateDirectories: true)
        let url = paths.selectionsDir.appendingPathComponent("selection-\(timestamp)-\(UUID().uuidString.prefix(8)).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(spec).write(to: url)
        return url
    }
}

struct LastScanRecord: Codable, Equatable {
    var generatedAt: String
    var itemCount: Int
    var totalBytes: UInt64
    var reclaimableBytes: UInt64
    var skippedBytes: UInt64

    init(result: ScanResult) {
        generatedAt = result.generatedAt ?? ""
        itemCount = result.summary.itemCount
        totalBytes = result.summary.totalBytes
        reclaimableBytes = result.summary.reclaimableBytes
        skippedBytes = result.summary.skippedBytes
    }

    enum CodingKeys: String, CodingKey {
        case generatedAt = "generated_at"
        case itemCount = "item_count"
        case totalBytes = "total_bytes"
        case reclaimableBytes = "reclaimable_bytes"
        case skippedBytes = "skipped_bytes"
    }
}

struct LastScanStore {
    var paths: AppPaths

    func load() -> LastScanRecord? {
        guard let data = try? Data(contentsOf: paths.lastScanFile) else { return nil }
        return try? JSONDecoder().decode(LastScanRecord.self, from: data)
    }

    func save(_ record: LastScanRecord) throws {
        try paths.ensureSupportDir()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: paths.lastScanFile)
    }
}

/// ISO-8601 UTC timestamp safe for filenames (colons → dashes).
func scourTimestamp() -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f.string(from: Date()).replacingOccurrences(of: ":", with: "-")
}

func scourISO8601Now() -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f.string(from: Date())
}
