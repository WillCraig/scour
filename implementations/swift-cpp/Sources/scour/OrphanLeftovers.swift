import AppKit
import Darwin
import Foundation

/// Issue #6: orphan app leftovers (explicitly NOT an uninstaller).
///
/// Only app support data whose owning app is absent from BOTH `/Applications`
/// and `~/Applications` may ever be deletable. This file is deliberately
/// conservative and fail-closed:
/// - Locations are the five enumerated user Library locations, direct
///   children only. Nothing is globbed or inferred transitively.
/// - Ownership is inferred only from the item's own name. Bundle-id-shaped
///   names (`com.vendor.App`, optionally `.plist` for Preferences and
///   LaunchAgents) are matched by exact bundle-id correspondence. Bare names
///   ("Google", "DeadApp") are never deletable: they cannot be unambiguously
///   tied to an absent app, so they are reported ambiguous/skipped.
/// - System/Apple-owned identifiers (`com.apple.*`) are always protected.
/// - Any exact OR related installed bundle id (prefix at a `.` boundary), and
///   any exact or token-related installed app name, makes the item unsafe.
/// - A running app whose bundle id/name matches (exact or related) refuses
///   the item. `SCOUR_FAKE_RUNNING_APPS` is a fixture-only test seam.
/// - If the app inventory cannot be read completely (unreadable app dir,
///   unreadable/malformed Info.plist for an `.app`), every orphan candidate
///   fails closed.
/// - `SCOUR_TEST_APP_DIRS` (colon-separated) is a fixture-only test seam
///   replacing `/Applications` and `~/Applications`; it is never used to
///   mutate anything and contract tests always point it at temp fixtures.
/// - This feature never removes or modifies an app bundle or any installed
///   app's data. There is no "uninstall" flow.

struct OrphanOwnerInference {
    enum Kind: Equatable {
        case bundleID
        case bareName
    }
    var kind: Kind
    var rawName: String
    /// Inferred owning bundle id (bundle-id-shaped names only).
    var bundleID: String?
    /// Inferred owning app name (last bundle-id component, or the bare name).
    var appName: String
}

struct OrphanAppInfo {
    var bundleID: String?
    var displayName: String
    /// Lowercased names: bundle base, CFBundleName, CFBundleDisplayName,
    /// CFBundleExecutable.
    var names: Set<String>
}

struct OrphanInventory {
    var apps: [OrphanAppInfo] = []
    var runningIDs: Set<String> = []
    var runningNameList: [String] = []
    var runningNames: Set<String> = []
    var complete: Bool = true
    var incompleteReason: String? = nil
    /// True when at least one app directory was inspected. If none of the
    /// app directories exist at all, absence cannot be established confidently
    /// and evaluation fails closed.
    var sawAppDirectory: Bool = false
}

enum OrphanLeftovers {
    static let relativeBases: [String] = [
        "Library/Application Support",
        "Library/Caches",
        "Library/Preferences",
        "Library/Containers",
        "Library/LaunchAgents",
    ]

    static func enumeratedBases(home: String) -> [String] {
        relativeBases.map { home + "/" + $0 }
    }

    static func isDirectChild(path: String, home: String) -> Bool {
        let p = ScourPaths.normalize(path)
        for base in enumeratedBases(home: home) {
            if ScourPaths.parent(of: p) == ScourPaths.normalize(base) { return true }
        }
        return false
    }

    /// A conservative "looks like a reverse-DNS bundle identifier" check:
    /// at least one dot, dot-separated components of letters/digits/`-`/`_`,
    /// no whitespace, and a leading alphabetic component of length >= 2.
    /// This is only used to decide whether ownership can be stated as a
    /// bundle-id correspondence; it never guesses a bundle id from a bare name.
    static func isBundleIDShaped(_ name: String) -> Bool {
        guard name.contains("."), !name.contains(" ") else { return false }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }
        for part in parts {
            guard !part.isEmpty else { return false }
            for u in part.unicodeScalars {
                let v = u.value
                let isAlpha = (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
                let isDigit = v >= 48 && v <= 57
                let isPunct = v == 45 || v == 95
                guard isAlpha || isDigit || isPunct else { return false }
            }
        }
        let first = parts[0]
        guard first.count >= 2 else { return false }
        for u in first.unicodeScalars {
            let v = u.value
            guard (v >= 65 && v <= 90) || (v >= 97 && v <= 122) else { return false }
        }
        return true
    }

    static func inference(path: String, home: String) -> OrphanOwnerInference? {
        let p = ScourPaths.normalize(path)
        guard isDirectChild(path: p, home: home) else { return nil }
        let parent = ScourPaths.parent(of: p)
        var name = (p as NSString).lastPathComponent
        if name.isEmpty || name.hasPrefix(".") { return nil }
        let prefParent = ScourPaths.normalize(home + "/Library/Preferences")
        let launchParent = ScourPaths.normalize(home + "/Library/LaunchAgents")
        if parent == prefParent || parent == launchParent {
            if name.lowercased().hasSuffix(".plist") {
                name = String(name.dropLast(".plist".count))
            }
        }
        guard !name.isEmpty, !name.hasPrefix(".") else { return nil }
        if isBundleIDShaped(name) {
            let last = name.split(separator: ".").last.map(String.init) ?? name
            return OrphanOwnerInference(kind: .bundleID, rawName: name, bundleID: name, appName: last)
        }
        return OrphanOwnerInference(kind: .bareName, rawName: name, bundleID: nil, appName: name)
    }

    /// Fixture-only seam: colon-separated app directories replacing
    /// `/Applications` and `~/Applications`. Unset => real dirs.
    static func appDirectories(home: String) -> [String] {
        if let raw = ProcessInfo.processInfo.environment["SCOUR_TEST_APP_DIRS"] {
            return raw.split(separator: ":").map { ScourPaths.normalize(String($0)) }
        }
        return ["/Applications", home + "/Applications"]
    }

    /// Fixture-only seam: comma-separated bundle ids/app names that are
    /// "running". Unset => live NSWorkspace running applications.
    static func runningOverride() -> [String]? {
        guard let raw = ProcessInfo.processInfo.environment["SCOUR_FAKE_RUNNING_APPS"] else { return nil }
        return raw.split(separator: ",").map {
            String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }.filter { !$0.isEmpty }
    }

    static func normalizeName(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Alphanumeric-only lowercase form for conservative ambiguity comparisons
    /// (never used to declare an app absent — only to refuse/skip on overlap).
    static func compactName(_ s: String) -> String {
        let lower = s.lowercased()
        return String(lower.unicodeScalars.filter { u in
            let v = u.value
            return (v >= 97 && v <= 122) || (v >= 48 && v <= 57)
        })
    }

    /// True when two app names look related by token/substring overlap. Used
    /// only to mark an item AMBIGUOUS (unsafe), never as an ownership match.
    static func namesLookRelated(_ a: String, _ b: String) -> Bool {
        let ca = compactName(a)
        let cb = compactName(b)
        guard ca.count >= 3, cb.count >= 3 else { return false }
        if ca == cb { return true }
        if ca.contains(cb) || cb.contains(ca) { return true }
        // Token-level overlap: "Acme Sync" vs "AcmeSync Helper".
        let ta = a.lowercased().split { $0 == " " || $0 == "-" || $0 == "_" || $0 == "." }.map(String.init).filter { $0.count >= 3 }
        let tb = Set(b.lowercased().split { $0 == " " || $0 == "-" || $0 == "_" || $0 == "." }.map(String.init).filter { $0.count >= 3 })
        for t in ta where tb.contains(t) { return true }
        return false
    }

    static func bundleIDsRelated(_ a: String, _ b: String) -> Bool {
        let la = a.lowercased()
        let lb = b.lowercased()
        if la == lb { return true }
        return la.hasPrefix(lb + ".") || lb.hasPrefix(la + ".")
    }

    /// Read app bundles (Info.plist for CFBundleIdentifier/names) and the
    /// running-app set. Read-only; never touches app bundles.
    static func buildInventory(home: String) -> OrphanInventory {
        var inv = OrphanInventory()

        for dir in appDirectories(home: home) {
            guard let st = ScourPaths.lstat(dir) else {
                // Missing ~/Applications is normal; missing /Applications is
                // not fatal here, but absence of the dir means no apps there.
                continue
            }
            let mode = st.st_mode & S_IFMT
            guard mode == S_IFDIR else {
                inv.complete = false
                inv.incompleteReason = "app directory \(dir) is not a regular directory"
                continue
            }
            if ScourPaths.isSymlink(dir) {
                inv.complete = false
                inv.incompleteReason = "app directory \(dir) is a symlink"
                continue
            }
            inv.sawAppDirectory = true
            var stack: [(String, Int)] = [(dir, 0)]
            while let (current, depth) = stack.popLast() {
                let entries: [String]
                do {
                    entries = try FileManager.default.contentsOfDirectory(atPath: current)
                } catch {
                    inv.complete = false
                    inv.incompleteReason = "cannot read app directory \(current): \(error.localizedDescription)"
                    continue
                }
                for name in entries {
                    if name.hasPrefix(".") { continue }
                    let child = current + "/" + name
                    guard let cst = ScourPaths.lstat(child) else {
                        inv.complete = false
                        inv.incompleteReason = "cannot stat app directory entry \(child)"
                        continue
                    }
                    let cmode = cst.st_mode & S_IFMT
                    if name.lowercased().hasSuffix(".app") {
                        let base = String(name.dropLast(4))
                        var info = OrphanAppInfo(bundleID: nil, displayName: base, names: [normalizeName(base)])
                        if cmode == S_IFLNK {
                            inv.complete = false
                            inv.incompleteReason = "app bundle \(child) is a symlink; metadata not read"
                            inv.apps.append(info)
                            continue
                        }
                        guard cmode == S_IFDIR else { continue }
                        let plistPath = child + "/Contents/Info.plist"
                        if ScourPaths.isSymlink(plistPath) {
                            inv.complete = false
                            inv.incompleteReason = "app Info.plist \(plistPath) is a symlink; metadata not read"
                            inv.apps.append(info)
                            continue
                        }
                        var ok = false
                        if let data = FileManager.default.contents(atPath: plistPath),
                           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                           let dict = plist as? [String: Any] {
                            ok = true
                            if let bid = dict["CFBundleIdentifier"] as? String, !bid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                info.bundleID = bid
                            }
                            for key in ["CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"] {
                                if let s = dict[key] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    info.names.insert(normalizeName(s))
                                    if key == "CFBundleName" || key == "CFBundleDisplayName" {
                                        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                                        if !t.isEmpty { info.displayName = t }
                                    }
                                }
                            }
                        }
                        if !ok {
                            inv.complete = false
                            inv.incompleteReason = "unreadable or malformed Info.plist at \(plistPath)"
                        }
                        inv.apps.append(info)
                        continue // never descend into an app bundle
                    }
                    if cmode == S_IFDIR && depth < 3 {
                        stack.append((child, depth + 1))
                    }
                }
            }
        }

        if let override = runningOverride() {
            for token in override {
                let t = normalizeName(token)
                guard !t.isEmpty else { continue }
                if t.contains(".") {
                    inv.runningIDs.insert(t)
                } else {
                    inv.runningNames.insert(t)
                    inv.runningNameList.append(token)
                }
            }
        } else {
            for app in NSWorkspace.shared.runningApplications {
                if let bid = app.bundleIdentifier, !bid.isEmpty {
                    inv.runningIDs.insert(bid.lowercased())
                }
                for candidate in [app.localizedName, app.bundleURL?.deletingPathExtension().lastPathComponent] {
                    if let s = candidate, !s.isEmpty {
                        let t = normalizeName(s)
                        inv.runningNames.insert(t)
                        inv.runningNameList.append(s)
                    }
                }
            }
        }
        return inv
    }

    struct Verdict {
        var deletable: Bool
        var reason: String
    }

    /// Fail-closed orphan classification. `deletable == true` means the item
    /// is an orphan of an app proven absent from the app inventory AND is not
    /// running; every other guard (protected paths, symlink, age, scope) is
    /// still applied afterwards by SafetyEvaluator.
    static func evaluate(path: String, home: String, inventory inv: OrphanInventory) -> Verdict {
        let p = ScourPaths.normalize(path)
        guard isDirectChild(path: p, home: home) else {
            return Verdict(deletable: false, reason: "not a direct child of an enumerated orphan location (Application Support, Caches, Preferences, Containers, LaunchAgents)")
        }
        guard let inf = inference(path: p, home: home) else {
            return Verdict(deletable: false, reason: "ambiguous ownership: hidden or unparseable item name; failing closed")
        }
        if let bid = inf.bundleID, bid.lowercased() == "com.apple" || bid.lowercased().hasPrefix("com.apple.") {
            return Verdict(deletable: false, reason: "system/Apple-owned data (\(bid)) is protected and never treated as an orphan candidate")
        }
        if !inv.complete {
            let why = inv.incompleteReason ?? "unknown app inventory error"
            return Verdict(deletable: false, reason: "app inventory incomplete (\(why)); failing closed — cannot establish owning app absence")
        }
        if !inv.sawAppDirectory {
            // No app directory existed/readable at all (e.g. a broken or
            // missing app location): fail closed rather than assuming every
            // bundle id on the system is orphaned.
            return Verdict(deletable: false, reason: "no readable app directory found (/Applications or ~/Applications); failing closed — cannot establish owning app absence")
        }

        // Running-app conflicts refuse (matched by exact/related bundle id or
        // exact/related app name). A running app may live outside the app dirs.
        if let bid = inf.bundleID {
            for rid in inv.runningIDs {
                if bundleIDsRelated(bid, rid) {
                    return Verdict(deletable: false, reason: "owning app bundle id \(rid) appears to be running; refusing — leftover not touched")
                }
            }
            if inv.runningNames.contains(normalizeName(inf.appName)) {
                return Verdict(deletable: false, reason: "owning app '\(inf.appName)' appears to be running; refusing — leftover not touched")
            }
            for rn in inv.runningNameList where namesLookRelated(inf.appName, rn) {
                return Verdict(deletable: false, reason: "ambiguous: inferred owner '\(inf.appName)' resembles running app '\(rn)'; refusing")
            }
        } else {
            let n = normalizeName(inf.rawName)
            if inv.runningNames.contains(n) {
                return Verdict(deletable: false, reason: "owning app '\(inf.rawName)' appears to be running; refusing — leftover not touched")
            }
            for rn in inv.runningNameList where namesLookRelated(inf.rawName, rn) {
                return Verdict(deletable: false, reason: "ambiguous: name '\(inf.rawName)' resembles running app '\(rn)'; refusing")
            }
        }

        switch inf.kind {
        case .bundleID:
            guard let bid = inf.bundleID else {
                return Verdict(deletable: false, reason: "ambiguous ownership: missing bundle id; failing closed")
            }
            let lowerBid = bid.lowercased()
            // Exact installed bundle id -> installed app data is protected.
            for app in inv.apps {
                if let ib = app.bundleID, ib.lowercased() == lowerBid {
                    return Verdict(deletable: false, reason: "owning app \(ib) is installed in /Applications or ~/Applications; installed app data is protected")
                }
            }
            // Related bundle id (helper/extension/parent) -> ambiguous/protected.
            for app in inv.apps {
                if let ib = app.bundleID, bundleIDsRelated(bid, ib) {
                    return Verdict(deletable: false, reason: "ambiguous: related to installed app bundle id \(ib); failing closed")
                }
            }
            // Last component matches an installed app name/executable -> never
            // claim orphan (missing/mismatched Info.plist or helper ids).
            let appNameNorm = normalizeName(inf.appName)
            for app in inv.apps {
                if app.names.contains(appNameNorm) {
                    return Verdict(deletable: false, reason: "ambiguous: inferred owner name '\(inf.appName)' matches installed app '\(app.displayName)'; failing closed")
                }
                if app.names.contains(where: { namesLookRelated(inf.appName, $0) }) {
                    return Verdict(deletable: false, reason: "ambiguous: inferred owner '\(inf.appName)' resembles installed app '\(app.displayName)'; failing closed")
                }
            }
            return Verdict(deletable: true, reason: "orphan leftover: owning app '\(inf.appName)' (\(bid)) is absent from /Applications and ~/Applications (match basis: bundle-id)")

        case .bareName:
            let n = normalizeName(inf.rawName)
            for app in inv.apps {
                if app.names.contains(n) {
                    return Verdict(deletable: false, reason: "owning app '\(inf.rawName)' is installed in /Applications or ~/Applications; installed app data is protected")
                }
            }
            for app in inv.apps {
                if app.names.contains(where: { namesLookRelated(inf.rawName, $0) }) {
                    return Verdict(deletable: false, reason: "ambiguous: name '\(inf.rawName)' resembles installed app '\(app.displayName)'; failing closed")
                }
            }
            return Verdict(deletable: false, reason: "ambiguous ownership: bare app-name item '\(inf.rawName)' has no bundle-id correspondence and cannot be proven to belong to an absent app; failing closed")
        }
    }
}
