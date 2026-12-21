import Foundation

/// Human-mode (non-JSON) byte formatting: 1024-based B/KiB/MiB/GiB/TiB/PiB,
/// one decimal at most with a trailing ".0" trimmed. This mirrors the menu
/// bar app's ScourFormat (apps/scour-menubar Formatting.swift) so the CLI
/// and the app render the same sizes the same way, with IEC unit labels.
/// Deterministic and locale-independent (no ByteCountFormatter) so human
/// output is stable to test. JSON output never uses this: it stays
/// byte-exact integers.
enum HumanFormat {
    static func bytes(_ value: UInt64) -> String {
        if value < 1024 { return "\(value) B" }
        let units = ["KiB", "MiB", "GiB", "TiB", "PiB"]
        var v = Double(value)
        var unit = "B"
        for u in units {
            v /= 1024
            unit = u
            if v < 1024 { break }
        }
        // Rounding to one decimal can push e.g. 1023.97 KiB to "1024 KiB";
        // promote to the next unit instead ("1 MiB").
        if v >= 1023.95, unit != units.last, let idx = units.firstIndex(of: unit) {
            v /= 1024
            unit = units[idx + 1]
        }
        let text = String(format: "%.1f", v)
        let trimmed = text.hasSuffix(".0") ? String(text.dropLast(2)) : text
        return "\(trimmed) \(unit)"
    }
}
