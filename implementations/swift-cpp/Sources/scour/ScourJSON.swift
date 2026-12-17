import Foundation

enum JSONOut {
    static func escape(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x00..<0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }

    static func nowRFC3339() -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return fmt.string(from: Date())
    }

    /// Summary totals over non-contained items only, except `freed`:
    /// a contained item deleted on its own (its ancestor survives) freed
    /// real bytes and is credited exactly once, while one deleted
    /// through its ancestor is already inside the ancestor's bytes (#14).
    /// Shared by the JSON document and the `--progress` terminal event
    /// so they cannot drift.
    static func summaryCounts(_ items: [Item]) -> (total: UInt64, reclaimable: UInt64, skipped: UInt64, freed: UInt64) {
        var total: UInt64 = 0
        var reclaimable: UInt64 = 0
        var skipped: UInt64 = 0
        var freed: UInt64 = 0
        let deletedPaths = Set(items.filter { $0.deleted == true }.map(\.path))
        for item in items {
            if item.containedBy == nil {
                total += item.bytes
                if item.safe { reclaimable += item.bytes } else { skipped += item.bytes }
            }
            if item.deleted == true {
                if let containedBy = item.containedBy {
                    if !deletedPaths.contains(containedBy) { freed += item.bytes }
                } else {
                    freed += item.bytes
                }
            }
        }
        return (total, reclaimable, skipped, freed)
    }

    static func scanJSON(
        command: String, mode: String, roots: [String], categories: [Category],
        olderThanDays: Int, includeGlobalCaches: Bool, items: [Item], errors: [ScourErrorEntry],
        selection: Selection? = nil
    ) -> String {
        // Summary aggregates count only non-contained items: a contained
        // item's bytes are already included in its ancestor's bytes, so
        // counting both would double-count total_bytes (SPEC dedupe rule).
        let s = summaryCounts(items)
        let total = s.total
        let reclaimable = s.reclaimable
        let skipped = s.skipped
        let freed = s.freed
        var byCat: [String: (count: Int, bytes: UInt64)] = [:]
        var byScope: [String: (count: Int, bytes: UInt64)] = [:]
        for item in items where item.containedBy == nil {
            var entry = byCat[item.category.rawValue] ?? (0, 0)
            entry.count += 1
            entry.bytes += item.bytes
            byCat[item.category.rawValue] = entry
            var scopeEntry = byScope[item.scope] ?? (0, 0)
            scopeEntry.count += 1
            scopeEntry.bytes += item.bytes
            byScope[item.scope] = scopeEntry
        }
        var lines: [String] = []
        lines.append("{")
        lines.append("  \"schema_version\": 1,")
        lines.append("  \"tool\": { \"name\": \"scour\", \"version\": \"0.1.0\", \"implementation\": \"swift-cpp\" },")
        lines.append("  \"command\": \(escape(command)),")
        lines.append("  \"mode\": \(escape(mode)),")
        lines.append("  \"generated_at\": \(escape(nowRFC3339())),")
        lines.append("  \"roots\": [\(roots.map(escape).joined(separator: ", "))],")
        var filtersLine = "  \"filters\": { \"categories\": [\(categories.map { escape($0.rawValue) }.joined(separator: ", "))], \"older_than_days\": \(olderThanDays), \"include_global_caches\": \(includeGlobalCaches)"
        if let selection {
            filtersLine += ", \"selection\": { \"paths\": [\(selection.paths.map(escape).joined(separator: ", "))], \"categories\": [\(selection.categories.map { escape($0.rawValue) }.joined(separator: ", "))]}"
        }
        filtersLine += " },"
        lines.append(filtersLine)
        lines.append("  \"summary\": {")
        lines.append("    \"item_count\": \(items.count),")
        lines.append("    \"total_bytes\": \(total),")
        lines.append("    \"reclaimable_bytes\": \(reclaimable),")
        lines.append("    \"skipped_bytes\": \(skipped),")
        lines.append("    \"freed_bytes\": \(freed),")
        let byCatParts = byCat.keys.sorted().map { key -> String in
            let e = byCat[key]!
            return "\(escape(key)): { \"item_count\": \(e.count), \"bytes\": \(e.bytes) }"
        }
        lines.append("    \"by_category\": { \(byCatParts.joined(separator: ", ")) },")
        let byScopeParts = byScope.keys.sorted().map { key -> String in
            let e = byScope[key]!
            return "\(escape(key)): { \"item_count\": \(e.count), \"bytes\": \(e.bytes) }"
        }
        lines.append("    \"by_scope\": { \(byScopeParts.joined(separator: ", ")) }")
        lines.append("  },")
        lines.append("  \"items\": [")
        for (idx, item) in items.enumerated() {
            var s = "    { \"path\": \(escape(item.path)), \"category\": \(escape(item.category.rawValue)), \"bytes\": \(item.bytes), \"file_count\": \(item.fileCount), \"age_days\": \(item.ageDays), \"safe\": \(item.safe), \"reason\": \(escape(item.reason)), \"scope\": \(escape(item.scope))"
            if let containedBy = item.containedBy { s += ", \"contained_by\": \(escape(containedBy))" }
            if item.pruneOnly { s += ", \"prune_only\": true" }
            if let selected = item.selected { s += ", \"selected\": \(selected)" }
            if let deleted = item.deleted { s += ", \"deleted\": \(deleted)" }
            s += " }"
            if idx < items.count - 1 { s += "," }
            lines.append(s)
        }
        lines.append("  ],")
        let errParts = errors.map { e in "{\"path\": \(escape(e.path)), \"message\": \(escape(e.message))}" }
        lines.append("  \"errors\": [\(errParts.joined(separator: ", "))]")
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    static func doctorJSON(checks: [(name: String, status: String, detail: String)], errors: [ScourErrorEntry]) -> String {
        var lines: [String] = []
        lines.append("{")
        lines.append("  \"schema_version\": 1,")
        lines.append("  \"tool\": { \"name\": \"scour\", \"version\": \"0.1.0\", \"implementation\": \"swift-cpp\" },")
        lines.append("  \"command\": \"doctor\",")
        lines.append("  \"generated_at\": \(escape(nowRFC3339())),")
        lines.append("  \"checks\": [")
        for (idx, c) in checks.enumerated() {
            var s = "    { \"name\": \(escape(c.name)), \"status\": \(escape(c.status)), \"detail\": \(escape(c.detail)) }"
            if idx < checks.count - 1 { s += "," }
            lines.append(s)
        }
        lines.append("  ],")
        let errParts = errors.map { e in "{\"path\": \(escape(e.path)), \"message\": \(escape(e.message))}" }
        lines.append("  \"errors\": [\(errParts.joined(separator: ", "))]")
        lines.append("}")
        return lines.joined(separator: "\n")
    }
}
