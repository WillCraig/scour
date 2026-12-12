import Darwin
import Foundation

/// Deterministic byte formatting (1024-based, one decimal at most).
/// Kept local instead of ByteCountFormatter so tests can assert exact
/// strings independent of locale.
enum ScourFormat {
    static func bytes(_ value: UInt64) -> String {
        if value < 1024 { return "\(value) B" }
        let units = ["KB", "MB", "GB", "TB", "PB"]
        var v = Double(value)
        var unit = "B"
        for u in units {
            v /= 1024
            unit = u
            if v < 1024 { break }
        }
        let text = String(format: "%.1f", v)
        let trimmed = text.hasSuffix(".0") ? String(text.dropLast(2)) : text
        return "\(trimmed) \(unit)"
    }

    static func age(days: Int) -> String {
        if days < 0 { return "age unknown" }
        if days == 0 { return "today" }
        if days == 1 { return "1d ago" }
        return "\(days)d ago"
    }
}

/// Free bytes on the boot volume, for the status-item summary. This is
/// a display stat only; no cleaning logic lives in the app.
func scourDiskFreeBytes() -> UInt64? {
    var vfs = statfs()
    guard statfs("/", &vfs) == 0 else { return nil }
    return UInt64(vfs.f_bavail) * UInt64(vfs.f_bsize)
}
