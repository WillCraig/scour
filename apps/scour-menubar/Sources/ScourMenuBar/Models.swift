import Foundation

// Codable mirrors of the engine's schema_version 1 JSON (docs/SPEC.md).
// The app is a dumb renderer: it decodes these, checks schema_version,
// and shows what the engine said. Any mismatch is an error state in
// which the app does nothing.

struct ToolInfo: Codable {
    var name: String
    var version: String
    var implementation: String
}

struct CategorySummary: Codable {
    var itemCount: Int
    var bytes: UInt64

    enum CodingKeys: String, CodingKey {
        case itemCount = "item_count"
        case bytes
    }
}

struct ScanSummary: Codable {
    var itemCount: Int
    var totalBytes: UInt64
    var reclaimableBytes: UInt64
    var skippedBytes: UInt64
    var freedBytes: UInt64
    var byCategory: [String: CategorySummary]?
    var byScope: [String: CategorySummary]?

    /// Sum of bytes over the given items the way the engine credits
    /// freed bytes (#14): a contained item counts only when its
    /// containing item is not also in the set (else its bytes are
    /// already inside the ancestor's).
    static func countedBytes(of items: [ScanItem]) -> UInt64 {
        let paths = Set(items.map(\.path))
        return items
            .filter { $0.containedBy == nil || !paths.contains($0.containedBy!) }
            .reduce(UInt64(0)) { $0 + $1.bytes }
    }

    enum CodingKeys: String, CodingKey {
        case itemCount = "item_count"
        case totalBytes = "total_bytes"
        case reclaimableBytes = "reclaimable_bytes"
        case skippedBytes = "skipped_bytes"
        case freedBytes = "freed_bytes"
        case byCategory = "by_category"
        case byScope = "by_scope"
    }
}

struct SelectionEcho: Codable {
    var paths: [String]?
    var categories: [String]?
}

struct ScanFilters: Codable {
    var categories: [String]?
    var olderThanDays: Int?
    var includeGlobalCaches: Bool?
    var selection: SelectionEcho?

    enum CodingKeys: String, CodingKey {
        case categories
        case olderThanDays = "older_than_days"
        case includeGlobalCaches = "include_global_caches"
        case selection
    }
}

struct ScanItem: Codable, Identifiable, Hashable {
    var path: String
    var category: String
    var bytes: UInt64
    var fileCount: UInt64
    var ageDays: Int
    var safe: Bool
    var reason: String
    var scope: String?
    var containedBy: String?
    var pruneOnly: Bool?
    var selected: Bool?
    var deleted: Bool?

    var id: String { path }

    /// Protected items carry the engine's reason; the app renders them
    /// as protected (and they are never selectable: `safe == false`).
    var isProtected: Bool {
        reason.hasPrefix("protected by config rule") || reason.hasPrefix("contains protected path")
    }

    /// Display path: last two components (item + parent) — coarse, like
    /// the engine's progress paths. Full path goes in the tooltip.
    var displayPath: String {
        let parts = path.split(separator: "/").map(String.init)
        if parts.count <= 2 { return path }
        return parts.suffix(2).joined(separator: "/")
    }

    enum CodingKeys: String, CodingKey {
        case path, category, bytes, safe, reason, scope, selected, deleted
        case fileCount = "file_count"
        case ageDays = "age_days"
        case containedBy = "contained_by"
        case pruneOnly = "prune_only"
    }
}

struct ScanErrorEntry: Codable {
    var path: String
    var message: String
}

struct ScanResult: Codable {
    var schemaVersion: Int
    var tool: ToolInfo
    var command: String
    var mode: String
    var generatedAt: String?
    var roots: [String]?
    var filters: ScanFilters?
    var summary: ScanSummary
    var items: [ScanItem]
    var errors: [ScanErrorEntry]?

    var isSchemaCompatible: Bool { schemaVersion == 1 && tool.name == "scour" }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case tool, command, mode, roots, filters, summary, items, errors
        case generatedAt = "generated_at"
    }
}

struct DoctorCheck: Codable, Identifiable, Hashable {
    var name: String
    var status: String
    var detail: String

    var id: String { name }
    var isProblem: Bool { status == "warn" || status == "fail" }
}

struct DoctorResult: Codable {
    var schemaVersion: Int
    var tool: ToolInfo
    var command: String
    var generatedAt: String?
    var checks: [DoctorCheck]
    var errors: [ScanErrorEntry]?

    var isSchemaCompatible: Bool { schemaVersion == 1 && tool.name == "scour" }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case tool, command, generatedAt, checks, errors
    }
}

/// One NDJSON progress event from the engine's `--progress` stderr
/// stream (SPEC "Progress stream"). All fields beyond the envelope are
/// optional because they vary by event kind.
struct ProgressEvent: Decodable, Hashable {
    var schemaVersion: Int
    var event: String
    var command: String
    var mode: String
    var phase: String
    var itemsScanned: Int
    var bytesFound: UInt64
    var currentPath: String?
    var percent: Double?
    // Deletion / error / terminal extras.
    var path: String?
    var category: String?
    var bytes: UInt64?
    var bytesFreed: UInt64?
    var verdict: String?
    var reason: String?
    var message: String?
    var itemCount: Int?
    var totalBytes: UInt64?
    var reclaimableBytes: UInt64?
    var skippedBytes: UInt64?
    var freedBytes: UInt64?
    var deletedCount: Int?
    var currentBytes: UInt64?
    var currentFiles: UInt64?

    enum Kind: String {
        case progress
        case error
        case done
        case cleanCompleted = "clean_completed"
        case itemDeleteStarted = "item_delete_started"
        case itemDeleted = "item_deleted"
        case itemDeleteFailed = "item_delete_failed"
        case itemSkippedUnsafe = "item_skipped_unsafe"
    }

    var kind: Kind? { Kind(rawValue: event) }

    var isTerminal: Bool { kind == .done || kind == .cleanCompleted }

    /// Parse one NDJSON line. Returns nil for anything malformed or
    /// schema-incompatible; callers ignore such lines (the final JSON
    /// document on stdout remains authoritative).
    static func parse(line: String) -> ProgressEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
        guard let ev = try? JSONDecoder().decode(ProgressEvent.self, from: data) else { return nil }
        guard ev.schemaVersion == 1, ev.kind != nil else { return nil }
        return ev
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case event, command, mode, phase
        case itemsScanned = "items_scanned"
        case bytesFound = "bytes_found"
        case currentPath = "current_path"
        case percent
        case path, category, bytes, verdict, reason, message
        case bytesFreed = "bytes_freed"
        case itemCount = "item_count"
        case totalBytes = "total_bytes"
        case reclaimableBytes = "reclaimable_bytes"
        case skippedBytes = "skipped_bytes"
        case freedBytes = "freed_bytes"
        case deletedCount = "deleted_count"
        case currentBytes = "current_bytes"
        case currentFiles = "current_files"
    }
}

/// The selection artifact handed to the engine (SPEC "Selection").
/// Written to the app's selections directory and kept as an auditable
/// record of exactly what was requested.
struct SelectionFileSpec: Codable {
    var schemaVersion: Int = 1
    var paths: [String]
    var categories: [String]?

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case paths, categories
    }
}
