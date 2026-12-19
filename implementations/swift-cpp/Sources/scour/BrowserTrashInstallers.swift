import AppKit
import Foundation

/// Browser cache locations (issue #5). Explicit per-browser list: no
/// globbing into profile data, no history/cookies/sessions/logins/bookmarks.
/// Cache directories only; discovery never descends into profile data.
struct BrowserCacheLocation {
    let browser: String
    let bundleID: String
    let relativeDir: String
}

enum BrowserCaches {
    static let locations: [BrowserCacheLocation] = [
        BrowserCacheLocation(browser: "safari", bundleID: "com.apple.Safari", relativeDir: "Library/Caches/com.apple.Safari"),
        BrowserCacheLocation(browser: "safari", bundleID: "com.apple.Safari", relativeDir: "Library/Caches/com.apple.Safari.SafeBrowsing"),
        BrowserCacheLocation(browser: "chrome", bundleID: "com.google.Chrome", relativeDir: "Library/Caches/Google/Chrome"),
        BrowserCacheLocation(browser: "firefox", bundleID: "org.mozilla.firefox", relativeDir: "Library/Caches/Firefox"),
        BrowserCacheLocation(browser: "arc", bundleID: "company.thebrowser.Browser", relativeDir: "Library/Caches/Arc"),
        BrowserCacheLocation(browser: "arc", bundleID: "company.thebrowser.Browser", relativeDir: "Library/Caches/company.thebrowser.Browser"),
    ]

    static func entries(home: String) -> [(browser: String, bundleID: String, path: String)] {
        locations.map { loc in
            (browser: loc.browser, bundleID: loc.bundleID, path: home + "/" + loc.relativeDir)
        }
    }

    /// Exact match against the enumerated cache directories (normalized).
    static func find(path: String, home: String) -> (browser: String, bundleID: String, path: String)? {
        let p = ScourPaths.normalize(path)
        for loc in locations {
            let base = home + "/" + loc.relativeDir
            if p == ScourPaths.normalize(base) {
                return (browser: loc.browser, bundleID: loc.bundleID, path: base)
            }
        }
        return nil
    }

    static func normalizeBrowserName(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Test seam: `SCOUR_FAKE_RUNNING_BROWSERS` (comma-separated browser
    /// names or bundle ids; empty string means none running) replaces the
    /// live process check so fixture tests never depend on the real desktop.
    static func runningOverride() -> Set<String>? {
        guard let raw = TestSeams.env("SCOUR_FAKE_RUNNING_BROWSERS") else { return nil }
        let parts = raw.split(separator: ",").map { normalizeBrowserName(String($0)) }.filter { !$0.isEmpty }
        return Set(parts)
    }

    /// Running browser refusal: fixture override first, then live
    /// NSWorkspace bundle-id match, then the shared process-table mapping
    /// (`checkMapped`) so helper/WebKit processes whose names differ from
    /// the bundle id are also caught. The caller supplies the evaluator's
    /// `RunningAppsProvider`; scan and deletion-time evaluate use fresh
    /// providers, so the same mapping is re-queried at deletion time.
    static func isRunning(browser: String, bundleID: String, runningApps: RunningAppsProvider? = nil) -> Bool {
        if let override = runningOverride() {
            return override.contains(browser.lowercased()) || override.contains(bundleID.lowercased())
        }
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == bundleID }) {
            return true
        }
        if let provider = runningApps, provider.checkMapped(name: bundleID).running {
            return true
        }
        return false
    }
}

enum TrashInstallerRules {
    /// Default age threshold (days) for installer leftovers when no
    /// explicit --older-than is given. Trash has NO default rule: emptying
    /// Trash requires an explicit --older-than N (N > 0).
    static let installerDefaultDays = 30
    static let installerExtensions: Set<String> = ["dmg", "pkg", "iso"]

    static func trashBase(home: String) -> String { home + "/.Trash" }
    static func installerBases(home: String) -> [String] { [home + "/Downloads", home + "/Desktop"] }

    static func isDirectChild(path: String, of base: String) -> Bool {
        let p = ScourPaths.normalize(path)
        let b = ScourPaths.normalize(base)
        return p != b && ScourPaths.parent(of: p) == b
    }

    static func installerExtension(path: String) -> String? {
        let ext = (path as NSString).pathExtension.lowercased()
        return installerExtensions.contains(ext) ? ext : nil
    }
}
