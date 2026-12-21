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
    static func summaryCounts(_ items: [Item]) -> (total: UInt64, reclaimable: UInt64, skipped: UInt64, freed: UInt64, trashed: UInt64) {
        var total: UInt64 = 0
        var reclaimable: UInt64 = 0
        var skipped: UInt64 = 0
        var freed: UInt64 = 0
        var trashed: UInt64 = 0
        let deletedPaths = Set(items.filter { $0.deleted == true }.map(\.path))
        for item in items {
            if item.containedBy == nil {
                total += item.bytes
                if item.safe { reclaimable += item.bytes } else { skipped += item.bytes }
            }
            if item.deleted == true {
                // Trashed bytes still occupy disk until Trash is emptied:
                // they are never counted as freed.
                let credited = (item.containedBy == nil || !deletedPaths.contains(item.containedBy!))
                if credited {
                    if item.disposition == "trashed" { trashed += item.bytes } else { freed += item.bytes }
                }
            }
        }
        return (total, reclaimable, skipped, freed, trashed)
    }

    static func scanJSON(
        command: String, mode: String, roots: [String], categories: [Category],
        olderThanDays: Int, includeGlobalCaches: Bool, items: [Item], errors: [ScourErrorEntry],
        selection: Selection? = nil, excludedPaths: [ExcludedPath] = [], permanent: Bool = false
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
        var filtersLine = "  \"filters\": { \"categories\": [\(categories.map { escape($0.rawValue) }.joined(separator: ", "))], \"older_than_days\": \(olderThanDays), \"include_global_caches\": \(includeGlobalCaches), \"permanent\": \(permanent)"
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
        lines.append("    \"trashed_bytes\": \(s.trashed),")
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
        // Report-only totals (issue #8): per-device and overall for ios-backup, plus snapshot totals.
        // Kept additive so existing summary checks (total_bytes etc.) still hold.
        var iosByDevice: [String: (count: Int, bytes: UInt64)] = [:]
        var iosOverallCount = 0
        var iosOverallBytes: UInt64 = 0
        var iosDeviceDetails: [String: [Item]] = [:]
        var tmCount = 0
        var tmTotalBytes: UInt64 = 0
        var tmKnownBytes: UInt64 = 0
        for item in items where item.containedBy == nil {
            if item.category == .iosBackup {
                let dev = item.deviceNameKnown ? (item.deviceName ?? "unknown") : "unknown"
                var e = iosByDevice[dev] ?? (0, 0)
                e.count += 1; e.bytes += item.bytes
                iosByDevice[dev] = e
                iosOverallCount += 1; iosOverallBytes += item.bytes
                iosDeviceDetails[dev, default: []].append(item)
            }
            if item.category == .timeMachineSnapshot {
                tmCount += 1
                tmTotalBytes += item.bytes
                if item.snapshotSizeKnown { tmKnownBytes += item.bytes }
            }
        }
        // Only emit report-only summary keys when relevant categories were enabled or items present,
        // to avoid cluttering every scan but keep JSON deterministic.
        let hasIOS = items.contains { $0.category == .iosBackup } || categories.contains(.iosBackup)
        let hasTM = items.contains { $0.category == .timeMachineSnapshot } || categories.contains(.timeMachineSnapshot)
        if hasIOS || hasTM {
            lines.append("  \"report_only_summary\": {")
            var roParts: [String] = []
            if hasIOS {
                let byDeviceStr = iosByDevice.keys.sorted().map { dev -> String in
                    let e = iosByDevice[dev]!
                    return "\(escape(dev)): { \"item_count\": \(e.count), \"bytes\": \(e.bytes) }"
                }.joined(separator: ", ")
                roParts.append("    \"ios_backups\": { \"item_count\": \(iosOverallCount), \"total_bytes\": \(iosOverallBytes), \"by_device\": { \(byDeviceStr) } }")
            }
            if hasTM {
                // Count snapshots with unknown size
                var unknownSizeCount = 0
                for it in items where it.category == .timeMachineSnapshot && !it.snapshotSizeKnown { unknownSizeCount += 1 }
                roParts.append("    \"time_machine_snapshots\": { \"item_count\": \(tmCount), \"total_bytes\": \(tmTotalBytes), \"total_bytes_known\": \(tmKnownBytes), \"unknown_size_count\": \(unknownSizeCount) }")
            }
            lines.append(roParts.joined(separator: ",\n"))
            lines.append("  },")
        }
        let exclParts = excludedPaths.map { e in "{\"path\": \(escape(e.path)), \"reason\": \(escape(e.reason))}" }
        lines.append("  \"excluded_paths\": [\(exclParts.joined(separator: ", "))],")
        lines.append("  \"items\": [")
        for (idx, item) in items.enumerated() {
            var s = "    { \"path\": \(escape(item.path)), \"category\": \(escape(item.category.rawValue)), \"bytes\": \(item.bytes), \"file_count\": \(item.fileCount), \"age_days\": \(item.ageDays), \"safe\": \(item.safe), \"reason\": \(escape(item.reason)), \"scope\": \(escape(item.scope))"
            if let containedBy = item.containedBy { s += ", \"contained_by\": \(escape(containedBy))" }
            if item.pruneOnly { s += ", \"prune_only\": true" }
            if item.reportOnly { s += ", \"report_only\": true" }
            if let ev = item.simulatorEvidence {
                let stateStr = ev.state.map { escape($0) } ?? "null"
                let lastUsedStr = ev.lastUsedAt.map { escape($0) } ?? "null"
                let runtimeStr = ev.runtime.map { escape($0) } ?? "null"
                let nameStr = ev.name.map { escape($0) } ?? "null"
                s += ", \"simulator\": { \"udid\": \(escape(ev.udid)), \"state\": \(stateStr), \"state_known\": \(ev.stateKnown), \"last_used_at\": \(lastUsedStr), \"runtime\": \(runtimeStr), \"name\": \(nameStr) }"
            }
            if item.category == .browserCache {
                if let browser = item.browser { s += ", \"browser\": \(escape(browser))" }
                s += ", \"browser_running\": \(item.browserRunning ?? false)"
            }
            if item.category == .installer, let itype = item.installerType {
                s += ", \"installer_type\": \(escape(itype))"
            }
            if item.category == .orphanLeftover {
                s += ", \"owner_app_name\": \(item.ownerAppName.map { escape($0) } ?? "null")"
                s += ", \"owner_bundle_id\": \(item.ownerBundleID.map { escape($0) } ?? "null")"
                s += ", \"match_basis\": \(item.matchBasis.map { escape($0) } ?? "null")"
            }
            if let selected = item.selected { s += ", \"selected\": \(selected)" }
            if let deleted = item.deleted { s += ", \"deleted\": \(deleted)" }
            if let disposition = item.disposition { s += ", \"disposition\": \(escape(disposition))" }
            if let trashPath = item.trashPath { s += ", \"trash_path\": \(escape(trashPath))" }
            // iOS backup metadata (fail-soft, never guessed)
            if item.category == .iosBackup {
                if let dn = item.deviceName { s += ", \"device_name\": \(escape(dn))" } else { s += ", \"device_name\": null" }
                s += ", \"device_name_known\": \(item.deviceNameKnown)"
                if let bd = item.backupDate { s += ", \"backup_date\": \(escape(bd))" } else { s += ", \"backup_date\": null" }
                s += ", \"backup_date_known\": \(item.backupDateKnown)"
            }
            if item.category == .timeMachineSnapshot {
                if let sd = item.snapshotDate { s += ", \"snapshot_date\": \(escape(sd))" } else { s += ", \"snapshot_date\": null" }
                s += ", \"snapshot_date_known\": \(item.snapshotDateKnown)"
                s += ", \"snapshot_size_known\": \(item.snapshotSizeKnown)"
                if let sn = item.snapshotName { s += ", \"snapshot_name\": \(escape(sn))" }
            }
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
