import Foundation

// MARK: - iOS Backup scanner (report-only, issue #8)

enum IOSBackupScanner {
    /// Backup root under fake/real $HOME.
    static func backupRoot(home: String) -> String {
        home + "/Library/Application Support/MobileSync/Backup"
    }

    /// Parse Info.plist at backupPath/Info.plist in a fail-soft way.
    /// Returns (deviceName, deviceNameKnown, backupDateRFC3339, backupDateKnown, errorMessage?)
    /// Never guesses: if plist unreadable or keys missing, returns nil for those fields and known=false.
    static func parseInfoPlist(backupPath: String) -> (String?, Bool, String?, Bool, String?) {
        // Never follow symlinks: a symlink backup (or symlinked Info.plist) is
        // reported as unknown metadata, not read through its target.
        guard !ScourPaths.isSymlink(backupPath) else {
            return (nil, false, nil, false, "symlink backup; metadata not read")
        }
        let plistPath = backupPath + "/Info.plist"
        guard !ScourPaths.isSymlink(plistPath) else {
            return (nil, false, nil, false, "symlinked Info.plist not read")
        }
        guard let data = FileManager.default.contents(atPath: plistPath) else {
            return (nil, false, nil, false, "Info.plist not readable")
        }
        do {
            let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            guard let dict = plist as? [String: Any] else {
                return (nil, false, nil, false, "Info.plist not a dictionary")
            }
            var deviceName: String? = nil
            var deviceKnown = false
            // Device Name keys tried in order
            for key in ["Device Name", "Display Name", "Target Name", "DeviceName"] {
                if let v = dict[key] as? String, !v.trimmingCharacters(in: .whitespaces).isEmpty {
                    deviceName = v
                    deviceKnown = true
                    break
                }
            }
            var backupDateStr: String? = nil
            var backupKnown = false
            for key in ["Last Backup Date", "LastBackupDate", "Backup Date", "Date"] {
                if let d = dict[key] as? Date {
                    backupDateStr = BackupISO8601.string(from: d)
                    backupKnown = true
                    break
                }
                if let s = dict[key] as? String {
                    // Try to parse as date string
                    if let parsed = BackupISO8601.date(from: s) ?? RFC3339Fallback.date(from: s) {
                        backupDateStr = BackupISO8601.string(from: parsed)
                        backupKnown = true
                        break
                    } else {
                        // Unparseable date string: fail soft to unknown; never
                        // emit an unverified raw value as a date.
                        backupDateStr = nil
                        backupKnown = false
                        break
                    }
                }
            }
            return (deviceName, deviceKnown, backupDateStr, backupKnown, nil)
        } catch {
            return (nil, false, nil, false, "Info.plist parse error: \(error.localizedDescription)")
        }
    }

    /// Fallback RFC3339 parsing for legacy plist date strings.
    private enum RFC3339Fallback {
        static func date(from s: String) -> Date? {
            let fmts = [
                "yyyy-MM-dd HH:mm:ss Z",
                "yyyy-MM-dd'T'HH:mm:ss'Z'",
                "yyyy-MM-dd'T'HH:mm:ssZ",
                "yyyy-MM-dd",
            ]
            for fmt in fmts {
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.timeZone = TimeZone(secondsFromGMT: 0)
                df.dateFormat = fmt
                if let d = df.date(from: s) { return d }
            }
            return nil
        }
    }

    private enum BackupISO8601 {
        static func string(from d: Date) -> String {
            let f = Foundation.ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            return f.string(from: d)
        }
        static func date(from s: String) -> Date? {
            let f = Foundation.ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: s)
        }
    }
}

// MARK: - Time Machine snapshot scanner (report-only, issue #8)

enum TMSnapshotScanner {
    struct Snapshot {
        var name: String
        var path: String // synthetic absolute path for JSON, e.g. /TimeMachine Snapshots/com.apple...
        var date: Date?
        var dateKnown: Bool
        var dateRFC3339: String?
        var ageDays: Int
    }

    /// Locate tmutil executable: env override SCOUR_TMUTIL first, then /usr/bin/tmutil.
    /// Returns nil if not found (no snapshots discovered, not an error).
    static func findTmutil() -> String? {
        if let env = TestSeams.env("SCOUR_TMUTIL"), !env.isEmpty {
            return env
        }
        if let env2 = TestSeams.env("SCOUR_FAKE_TMUTIL"), !env2.isEmpty {
            return env2
        }
        let candidates = ["/usr/bin/tmutil", "/System/Library/PrivateFrameworks/TMHelper.framework/Helpers/tmutil"]
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) { return c }
        // Also check PATH
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let p = String(dir) + "/tmutil"
                if FileManager.default.isExecutableFile(atPath: p) { return p }
            }
        }
        return nil
    }

    /// Run tmutil listlocalsnapshots / and parse snapshot names.
    static func listSnapshots(tmutil: String) -> (names: [String], error: String?) {
        let result = GitRunner.run(executable: tmutil, args: ["listlocalsnapshots", "/"], timeoutSeconds: 8)
        if result.timedOut {
            return ([], "tmutil listlocalsnapshots timed out")
        }
        if result.exitCode != 0 {
            // tmutil returns non-zero when no snapshots or unsupported volume; treat as empty without error if output empty
            if result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return ([], nil)
            }
            return ([], "tmutil listlocalsnapshots failed (exit \(result.exitCode)): \(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let lines = result.stdout.components(separatedBy: "\n")
        var names: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("Snapshots for") { continue }
            if trimmed.hasPrefix("com.apple.TimeMachine.") {
                names.append(trimmed)
            } else if trimmed.contains("com.apple.TimeMachine") {
                // Extract token if line contains extra text
                let tokens = trimmed.split(separator: " ")
                for tok in tokens where tok.hasPrefix("com.apple.TimeMachine") {
                    names.append(String(tok))
                }
            }
        }
        return (names, nil)
    }

    /// Parse snapshot name to date. Expected format: com.apple.TimeMachine.YYYY-MM-DD-HHMMSS[.local|.backup...]
    static func parseDate(from name: String) -> (Date?, Bool, String?) {
        let prefix = "com.apple.TimeMachine."
        guard let range = name.range(of: prefix) else { return (nil, false, nil) }
        let rest = String(name[range.upperBound...])
        // rest like "2023-10-12-100000.local" -> take first 17 chars "2023-10-12-100000"
        let components = rest.split(separator: ".")
        guard let datePart = components.first else { return (nil, false, nil) }
        // datePart should be 2023-10-12-100000
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyy-MM-dd-HHmmss"
        if let d = df.date(from: String(datePart)) {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            let rfc = iso.string(from: d)
            return (d, true, rfc)
        }
        // Try alternative with hyphens: 2023-10-12-10-00-00?
        df.dateFormat = "yyyy-MM-dd-HH-mm-ss"
        if let d = df.date(from: String(datePart)) {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            let rfc = iso.string(from: d)
            return (d, true, rfc)
        }
        return (nil, false, nil)
    }

    static func syntheticPath(for name: String) -> String {
        // Use a synthetic absolute path under / for JSON; global scope, not inside roots.
        // Choose /TimeMachineSnapshots/<name> to avoid colliding with real paths and keep byte-order sorting stable.
        return "/TimeMachineSnapshots/" + name
    }

    static func snapshots(home: String) -> [Snapshot] {
        guard let tmutil = findTmutil() else {
            return []
        }
        let (names, _) = listSnapshots(tmutil: tmutil)
        var out: [Snapshot] = []
        let now = Date()
        for name in names {
            let (date, known, rfc) = parseDate(from: name)
            let age: Int
            if let d = date {
                let sec = now.timeIntervalSince(d)
                age = sec < 0 ? 0 : Int(sec / 86400)
            } else {
                age = -1
            }
            out.append(Snapshot(name: name, path: syntheticPath(for: name), date: date, dateKnown: known, dateRFC3339: rfc, ageDays: age))
        }
        return out
    }

    /// For fixture tests: when SCOUR_FAKE_TMUTIL_OUTPUT is set to a newline-separated list of snapshot names,
    /// use that instead of invoking tmutil. Allows deterministic fixture snapshots without real tmutil.
    static func fixtureSnapshots() -> [Snapshot]? {
        if let fake = TestSeams.env("SCOUR_FAKE_TMUTIL_OUTPUT") {
            let names = fake.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && $0.hasPrefix("com.apple.TimeMachine") }
            var out: [Snapshot] = []
            let now = Date()
            for name in names {
                let (date, known, rfc) = parseDate(from: name)
                let age = date.map { Int(now.timeIntervalSince($0) / 86400) } ?? -1
                out.append(Snapshot(name: name, path: syntheticPath(for: name), date: date, dateKnown: known, dateRFC3339: rfc, ageDays: max(0, age)))
            }
            return out
        }
        return nil
    }
}

// MARK: - Discovery extensions for report-only categories

extension Discovery {
    mutating func scanIOSBackups(home: String, enabled: Set<Category>, roots: [String], includeGlobal: Bool) {
        guard enabled.contains(.iosBackup) else { return }
        let base = IOSBackupScanner.backupRoot(home: home)
        let insideRoots = roots.contains { ScourPaths.isInside(child: base, parent: $0) }
        if !insideRoots, !includeGlobal { return }
        guard ScourPaths.lstat(base) != nil else { return }
        if ScourPaths.isSymlink(base) {
            guard let info = checkBase(base) else { return }
            _ = info
            add(path: base, category: .iosBackup)
            return
        }
        guard ScourPaths.isDirectory(base) else { return }
        guard let info = checkBase(base) else { return }
        do {
            for name in try FileManager.default.contentsOfDirectory(atPath: base) {
                if name.hasPrefix(".") { continue }
                let child = base + "/" + name
                guard let st = checkEntry(child, referenceDev: info.dev) else { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFDIR || mode == S_IFLNK {
                    add(path: child, category: .iosBackup)
                }
            }
        } catch {
            errors.append(ScourErrorEntry(path: base, message: "cannot read iOS backup directory: \(error.localizedDescription)"))
        }
    }

    mutating func scanTMSnapshots(enabled: Set<Category>, roots: [String], includeGlobal: Bool) {
        guard enabled.contains(.timeMachineSnapshot) else { return }
        // Snapshots are system global; honor confinement: require includeGlobal unless a root covers "/".
        let rootCoversSystem = roots.contains { $0 == "/" || ScourPaths.isInside(child: "/TimeMachineSnapshots", parent: $0) }
        if !includeGlobal, !rootCoversSystem { return }
        // Discovery adds synthetic snapshot paths as candidates; actual Item creation happens in collect phase.
        // We add candidates here via a temporary holder; the real snapshot list is fetched later in collectItems.
        // To keep Discovery purely about candidates, add placeholder candidates for each snapshot discovered now.
        let snapshots: [TMSnapshotScanner.Snapshot]
        if let fixture = TMSnapshotScanner.fixtureSnapshots() {
            snapshots = fixture
        } else if let tmutil = TMSnapshotScanner.findTmutil() {
            let (names, err) = TMSnapshotScanner.listSnapshots(tmutil: tmutil)
            if let err { errors.append(ScourErrorEntry(path: "/TimeMachineSnapshots", message: err)) }
            var list: [TMSnapshotScanner.Snapshot] = []
            let now = Date()
            for name in names {
                let (date, known, rfc) = TMSnapshotScanner.parseDate(from: name)
                let age = date.map { Int(now.timeIntervalSince($0) / 86400) } ?? -1
                list.append(.init(name: name, path: TMSnapshotScanner.syntheticPath(for: name), date: date, dateKnown: known, dateRFC3339: rfc, ageDays: max(0, age)))
            }
            snapshots = list
        } else {
            // No tmutil available: no snapshots, but not an error — report gracefully in human output.
            // Add no candidates; doctor will warn.
            return
        }
        for snap in snapshots {
            add(path: snap.path, category: .timeMachineSnapshot)
        }
    }
}
