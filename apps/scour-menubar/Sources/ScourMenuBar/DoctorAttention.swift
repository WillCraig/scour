import Foundation

/// One user-actionable doctor problem surfaced as the S5 attention
/// state. Pure mapping from engine doctor checks — the app presents
/// the engine's own detail strings and never invents verdicts.
struct AttentionItem: Identifiable, Equatable {
    var id: String
    var title: String
    var detail: String
    /// True when the fix is granting Full Disk Access (deep-link to
    /// the System Settings pane; the app cannot grant it itself).
    var showsFDASettingsButton: Bool
}

/// Map doctor checks to attention items.
///
/// Deliberately NOT attention: the `simulator` check (warns permanently
/// until v1.1 discovery ships — showing it would make .attention a
/// permanent state) and `category-locations` (zero known locations on
/// a fresh machine is informational). Both remain visible in the
/// doctor details list.
func scourDoctorAttention(checks: [DoctorCheck]) -> [AttentionItem] {
    var out: [AttentionItem] = []
    for check in checks where check.isProblem {
        switch check.name {
        case "config":
            if check.status == "fail" {
                out.append(AttentionItem(
                    id: check.name,
                    title: "Scour config problem",
                    detail: check.detail,
                    showsFDASettingsButton: false))
            } else {
                out.append(AttentionItem(
                    id: check.name,
                    title: "No paths are protected",
                    detail: "scour's protected list is empty, so nothing is protected from deletion. Add protected paths to ~/.config/scour/config.toml. (\(check.detail))",
                    showsFDASettingsButton: false))
            }
        case "full-disk-access":
            out.append(AttentionItem(
                id: check.name,
                title: "Full Disk Access may be missing",
                detail: "scour may be unable to read some Library locations. Grant Full Disk Access to the scour app (and the engine it launches) in System Settings. (\(check.detail))",
                showsFDASettingsButton: true))
        case "git":
            if check.status == "fail" {
                out.append(AttentionItem(
                    id: check.name,
                    title: "Git not found",
                    detail: "Git-guarded items will be treated as unsafe. Install git or fix PATH. (\(check.detail))",
                    showsFDASettingsButton: false))
            }
        case "disk-free":
            out.append(AttentionItem(
                id: check.name,
                title: "Low disk space",
                detail: check.detail,
                showsFDASettingsButton: false))
        default:
            break
        }
    }
    return out
}

/// Deep link to the Full Disk Access pane (Privacy & Security →
/// Full Disk Access). The app can explain and link; it cannot grant.
let scourFDASettingsURLString = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
