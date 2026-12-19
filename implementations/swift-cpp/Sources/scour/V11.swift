import Darwin
import Foundation

/// v1.1 Mole-style coverage (issue #4): simulator/XCTest devices,
/// DeviceSupport, package caches, per-app Library caches/logs. Every new
/// category is opt-in (`--category` plus global scope) and inherits all
/// existing guards; simulator-family verdicts additionally require known
/// `Shutdown` state from `simctl` plus recency evidence. Unknown state
/// always fails closed. Deletion of simulator devices goes through
/// `simctl delete`, never raw `rm`.
///
/// Testing seam: `$SCOUR_SIMCTL` names a simctl-compatible executable
/// invoked directly (without the `simctl` subcommand prefix); the
/// default is `/usr/bin/xcrun simctl`. `$SCOUR_PS` similarly overrides
/// the `ps` binary used for the library-caches running-app check. These
/// exist only in binaries compiled with `SCOUR_TEST_SEAMS` so contract
/// tests can drive fixtures without touching real simulators or
/// processes (mirrors the existing `$HOME` seam); production builds
/// ignore them.

struct SimulatorEvidence {
    var udid: String
    var state: String? = nil
    var stateKnown: Bool = false
    var lastUsedAt: String? = nil
    var runtime: String? = nil
    var name: String? = nil
}

enum SimctlRunner {
    static func overrideExecutable() -> String? {
        if let v = TestSeams.env("SCOUR_SIMCTL"), !v.isEmpty {
            return v
        }
        return nil
    }

    static func available() -> Bool {
        if let exe = overrideExecutable() {
            return FileManager.default.isExecutableFile(atPath: exe)
        }
        return FileManager.default.isExecutableFile(atPath: "/usr/bin/xcrun")
    }

    static func run(_ args: [String], timeoutSeconds: Double = 20) -> CommandResult {
        if let exe = overrideExecutable() {
            return GitRunner.run(executable: exe, args: args, timeoutSeconds: timeoutSeconds)
        }
        return GitRunner.run(executable: "/usr/bin/xcrun", args: ["simctl"] + args, timeoutSeconds: timeoutSeconds)
    }
}

final class SimctlOracle: @unchecked Sendable {
    struct DeviceInfo {
        var state: String
        var runtime: String?
        var name: String?
        var lastUsedEpoch: Double?
    }

    private var loaded = false
    private var devices: [String: DeviceInfo] = [:]
    private var bootedRuntimes: Set<String> = []
    private let lock = NSLock()

    private func load() {
        lock.lock()
        defer { lock.unlock() }
        if loaded { return }
        loaded = true
        let result = SimctlRunner.run(["list", "devices", "-j"], timeoutSeconds: 20)
        guard result.exitCode == 0, !result.timedOut,
              let data = result.stdout.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let top = obj as? [String: Any],
              let groups = top["devices"] as? [String: Any] else {
            return // unknown state: every simulator verdict fails closed
        }
        for (runtimeId, value) in groups {
            guard let devs = value as? [[String: Any]] else { continue }
            var runtimeHasBooted = false
            for dev in devs {
                guard let udid = dev["udid"] as? String,
                      let state = dev["state"] as? String else { continue }
                let runtime = (dev["runtime"] as? String) ?? runtimeId
                var lastUsed: Double? = nil
                if let s = dev["lastUsedAt"] as? String {
                    lastUsed = SimctlOracle.parseRFC3339(s)
                } else if let n = dev["lastUsedAt"] as? NSNumber {
                    lastUsed = n.doubleValue
                }
                devices[udid] = DeviceInfo(
                    state: state, runtime: runtime,
                    name: dev["name"] as? String, lastUsedEpoch: lastUsed
                )
                if state == "Booted" { runtimeHasBooted = true }
            }
            if runtimeHasBooted { bootedRuntimes.insert(runtimeId) }
        }
    }

    static func parseRFC3339(_ s: String) -> Double? {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        if let d = fmt.date(from: s) { return d.timeIntervalSince1970 }
        let fmt2 = ISO8601DateFormatter()
        fmt2.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt2.date(from: s)?.timeIntervalSince1970
    }

    static func rfc3339(epoch: Double) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return fmt.string(from: Date(timeIntervalSince1970: epoch))
    }

    /// Plist corroboration (`device.plist` beside the device data). The
    /// plist alone never establishes known state — `state` int semantics
    /// are CoreSimulator-internal — but its `lastUsedAt`/runtime/name
    /// supplement simctl evidence when simctl omits them.
    private func plistEvidence(path: String) -> (lastUsedEpoch: Double?, runtime: String?, name: String?)? {
        guard !ScourPaths.isSymlink(path) else { return nil }
        let plistPath = path + "/device.plist"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
              let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = obj as? [String: Any] else { return nil }
        var lastUsed: Double? = nil
        if let d = dict["lastUsedAt"] as? Date { lastUsed = d.timeIntervalSince1970 }
        return (lastUsed, dict["runtime"] as? String, dict["name"] as? String)
    }

    /// Evidence snapshot for JSON output. `stateKnown` is true only when
    /// simctl reported this UDID; a missing entry stays unknown (nil
    /// state) even if a plist exists.
    func evidence(udid: String, path: String) -> SimulatorEvidence {
        load()
        let info = devices[udid]
        let plist = plistEvidence(path: path)
        var ev = SimulatorEvidence(udid: udid)
        ev.state = info?.state
        ev.stateKnown = info != nil
        if let epoch = info?.lastUsedEpoch ?? plist?.lastUsedEpoch {
            ev.lastUsedAt = SimctlOracle.rfc3339(epoch: epoch)
        }
        ev.runtime = info?.runtime ?? plist?.runtime
        ev.name = info?.name ?? plist?.name
        return ev
    }

    /// Simulator-family verdict. Returns nil when the device passes the
    /// simulator-specific checks (generic guards still apply), else a
    /// fail-closed (false, reason). Only exact `Shutdown` passes; unknown
    /// or any other state refuses. Devices on a runtime with a booted
    /// sibling refuse (extra scrutiny for in-use runtimes). Recency uses
    /// both last-used evidence and the generic newest-mtime age.
    func refusal(udid: String, path: String, thresholdDays: Int) -> (Bool, String)? {
        load()
        guard let info = devices[udid] else {
            return (false, "simulator state unknown for \(udid) (not reported by simctl); failing closed")
        }
        guard info.state == "Shutdown" else {
            return (false, "simulator state is \(info.state) for \(udid); only Shutdown devices are eligible")
        }
        if let runtime = info.runtime, bootedRuntimes.contains(runtime) {
            return (false, "runtime \(runtime) has a booted device; refusing devices on a runtime in use")
        }
        let lastUsedEpoch = info.lastUsedEpoch ?? plistEvidence(path: path)?.lastUsedEpoch
        if let epoch = lastUsedEpoch {
            let age = max(0, Int((Date().timeIntervalSince1970 - epoch) / 86400))
            if age < thresholdDays {
                return (false, "simulator last used \(age)d ago (threshold \(thresholdDays)d); too recent")
            }
        }
        return nil
    }
}

/// Running-app detection for per-app Library caches. The snapshot is
/// loaded once per evaluator (per item at deletion time, so re-checks
/// see fresh process state). Any failure to obtain `ps` output marks
/// the check unknown, and callers fail closed.
final class RunningAppsProvider: @unchecked Sendable {
    private var loaded = false
    private var known = false
    private var lines: [String] = []
    private let lock = NSLock()

    private func load() {
        lock.lock()
        defer { lock.unlock() }
        if loaded { return }
        loaded = true
        let exe = TestSeams.env("SCOUR_PS").flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/ps"
        let result = GitRunner.run(executable: exe, args: ["-axo", "command="], timeoutSeconds: 10)
        guard result.exitCode == 0, !result.timedOut else { return }
        known = true
        lines = result.stdout.components(separatedBy: "\n").map { $0.lowercased() }
    }

    /// Conservative match (false positives refuse deletion, the safe
    /// direction): the app name, or any significant name token, appearing
    /// in a running command line counts as running. Generic bundle-id
    /// tokens (`com`, `apple`, …) are ignored so `com.apple.Safari`
    /// matches the Safari process. Known bundle ids / cache names also
    /// match their enumerated owning process names/argv tokens from
    /// `RunningAppMapping`, so e.g. `com.apple.DeveloperTools` refuses
    /// while Xcode/xcodebuild is running. Unknown names keep the original
    /// basename/token behavior.
    func check(appName: String) -> (known: Bool, running: Bool) {
        load()
        guard known else { return (false, false) }
        let lower = appName.lowercased()
        if lines.contains(where: { $0.contains(lower) }) { return (true, true) }
        let mapped = RunningAppMapping.ownerTokens(forName: appName)
        if !mapped.isEmpty {
            for line in lines {
                for token in mapped where RunningAppMapping.lineContainsToken(line, token) {
                    return (true, true)
                }
            }
        }
        let stop: Set<String> = ["com", "apple", "org", "net", "app", "cache"]
        let tokens = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 4 && !stop.contains($0) }
        for line in lines {
            for token in tokens where line.contains(token) { return (true, true) }
        }
        return (true, false)
    }

    /// Mapping-only variant for categories whose owning bundle ids are
    /// enumerated and already mapped (browser caches): match the exact
    /// bundle id or its mapped process tokens without the broad fallback
    /// tokens (which for e.g. `company.thebrowser.Browser` would include
    /// generic `browser`).
    func checkMapped(name: String) -> (known: Bool, running: Bool) {
        load()
        guard known else { return (false, false) }
        let lower = name.lowercased()
        if lines.contains(where: { $0.contains(lower) }) { return (true, true) }
        for line in lines {
            for token in RunningAppMapping.ownerTokens(forName: name)
            where RunningAppMapping.lineContainsToken(line, token) {
                return (true, true)
            }
        }
        return (true, false)
    }
}

enum DeviceSupportVersion {
    /// First dotted-numeric token in a DeviceSupport directory name,
    /// e.g. `27.2.1` in `iPad13,1 27.2.1 (24B156)` or `15.0` in
    /// `15.0 (20A362)`. Nil when unparseable.
    static func parse(_ basename: String) -> [Int]? {
        for token in basename.split(separator: " ") {
            let parts = token.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count >= 2,
                  parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isNumber } }) else { continue }
            var ints: [Int] = []
            var ok = true
            for p in parts {
                if let v = Int(p) { ints.append(v) } else { ok = false; break }
            }
            guard ok else { continue }
            return ints
        }
        return nil
    }

    static func compare(_ a: [Int], _ b: [Int]) -> Int {
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }

    /// Newest parseable version among current DeviceSupport children,
    /// read fresh from disk (called per scan and per deletion re-check).
    static func newest(home: String) -> [Int]? {
        let base = home + "/Library/Developer/Xcode/iOS DeviceSupport"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base) else { return nil }
        var best: [Int]? = nil
        for name in names {
            guard let v = parse(name) else { continue }
            if best == nil || compare(v, best!) > 0 { best = v }
        }
        return best
    }
}

extension Discovery {
    /// UDID-shaped directory names only (8-4-4-4-12 hex). Anything else
    /// under a devices base is not a device item.
    static func isUDID(_ name: String) -> Bool {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        let lengths = [8, 4, 4, 4, 12]
        guard parts.count == lengths.count else { return false }
        for (part, len) in zip(parts, lengths) {
            guard part.count == len,
                  part.allSatisfy({ $0.isHexDigit }) else {
                return false
            }
        }
        return true
    }

    /// Direct UDID-named children of a simulator devices base. The base
    /// itself is never an item; non-UDID children are ignored.
    mutating func scanDeviceChildren(base: String, category: Category, enabled: Set<Category>) {
        guard enabled.contains(category) else { return }
        guard ScourPaths.isDirectory(base), !ScourPaths.isSymlink(base) else { return }
        do {
            for name in try FileManager.default.contentsOfDirectory(atPath: base) where Discovery.isUDID(name) {
                let child = base + "/" + name
                guard let st = ScourPaths.lstat(child) else { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFDIR || mode == S_IFLNK {
                    add(path: child, category: category)
                }
            }
        } catch {
            errors.append(ScourErrorEntry(path: base, message: "cannot read directory: \(error.localizedDescription)"))
        }
    }

    /// XCTest device bases (created by `xcodebuild test` clones on some
    /// Xcode versions). Absent bases simply yield no items; on systems
    /// where test clones live under CoreSimulator/Devices they are
    /// covered by the `simulator` category instead.
    mutating func scanXCTestDevices(home: String, enabled: Set<Category>) {
        scanDeviceChildren(base: home + "/Library/Developer/CoreSimulator/XCTestDevices", category: .xctestDevice, enabled: enabled)
        scanDeviceChildren(base: home + "/Library/Developer/Xcode/XCTestDevices", category: .xctestDevice, enabled: enabled)
    }

    /// Direct children of `iOS DeviceSupport` (one per OS version).
    mutating func scanDeviceSupport(home: String, enabled: Set<Category>) {
        guard enabled.contains(.deviceSupport) else { return }
        let base = home + "/Library/Developer/Xcode/iOS DeviceSupport"
        guard ScourPaths.isDirectory(base), !ScourPaths.isSymlink(base) else { return }
        do {
            for name in try FileManager.default.contentsOfDirectory(atPath: base) {
                let child = base + "/" + name
                guard let st = ScourPaths.lstat(child) else { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFDIR || mode == S_IFLNK {
                    add(path: child, category: .deviceSupport)
                }
            }
        } catch {
            errors.append(ScourErrorEntry(path: base, message: "cannot read directory: \(error.localizedDescription)"))
        }
    }

    /// Direct children of a per-app Library base (Caches/Logs). Excluded
    /// names stay owned by their dedicated categories (e.g. Homebrew and
    /// pip under Library/Caches) so paths are never double-categorised.
    /// Library/Logs also has top-level regular log files (e.g. install
    /// logs); callers opt in to regular files explicitly. Special files
    /// (FIFOs, sockets, devices) are never candidates, and symlinks are
    /// added only as refused-in-safety candidates, never followed.
    mutating func scanLibraryChildren(base: String, category: Category, enabled: Set<Category>, exclude: Set<String>, includeRegularFiles: Bool = false) {
        guard enabled.contains(category) else { return }
        guard ScourPaths.isDirectory(base), !ScourPaths.isSymlink(base) else { return }
        do {
            for name in try FileManager.default.contentsOfDirectory(atPath: base) where !exclude.contains(name) {
                let child = base + "/" + name
                guard let st = ScourPaths.lstat(child) else { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFDIR || mode == S_IFLNK || (includeRegularFiles && mode == S_IFREG) {
                    add(path: child, category: category)
                }
            }
        } catch {
            errors.append(ScourErrorEntry(path: base, message: "cannot read directory: \(error.localizedDescription)"))
        }
    }
}
