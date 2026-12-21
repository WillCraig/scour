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
        let result = SimctlRunner.run(["list", "devices", "--json"], timeoutSeconds: 20)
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
/// the check unknown, and callers fail closed. `ps` includes PID/PPID so
/// scour's own process and its entire ancestor chain can be excluded:
/// a launcher shell or the test runner's command line may mention the
/// cache/selection filename and must never count as the app running.
final class RunningAppsProvider: @unchecked Sendable {
    private var loaded = false
    private var known = false
    private var processes: [RunningProcess] = []
    private let lock = NSLock()

    private func load() {
        lock.lock()
        defer { lock.unlock() }
        if loaded { return }
        loaded = true
        let exe = TestSeams.env("SCOUR_PS").flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/ps"
        let result = GitRunner.run(executable: exe, args: ["-axo", "pid=,ppid=,command="], timeoutSeconds: 10)
        guard result.exitCode == 0, !result.timedOut else { return }
        known = true
        let parsed = result.stdout.components(separatedBy: "\n").compactMap {
            RunningProcess.parsePSLine($0)
        }
        var parentByPID: [Int: Int] = [:]
        for proc in parsed {
            if let pid = proc.pid, let ppid = proc.ppid { parentByPID[pid] = ppid }
        }
        // Exclude our own PID and the ancestor chain up to launchd. Cap the
        // walk so malformed/cyclic fixture tables can never loop forever.
        var excluded = Set<Int>()
        var cur = Int(getpid())
        for _ in 0..<64 {
            if cur <= 0 || !excluded.insert(cur).inserted { break }
            let parent: Int?
            if let p = parentByPID[cur] {
                parent = p
            } else if cur == Int(getpid()) {
                parent = Int(getppid())
            } else {
                parent = nil
            }
            guard let next = parent, next > 0, next != cur else { break }
            cur = next
        }
        processes = parsed.filter { proc in
            guard let pid = proc.pid else { return true }
            return !excluded.contains(pid)
        }
    }

    /// Conservative match, narrowed so argv arguments cannot self-match:
    /// known bundle-id/cache names use the enumerated mapping (#31,
    /// boundary-aware tokens over the command line, unchanged except
    /// own-PID/ancestor exclusion). Unknown names match only process
    /// identity — executable basename, a `.app` bundle name the executable
    /// lives in, or (narrowly) an interpreter's exact script basename/stem
    /// — never arbitrary argv filenames/paths. This keeps real detections
    /// (`/opt/homebrew/bin/deno run`, an executable inside a matching
    /// `.app`, mapped Xcode/DeveloperTools processes) while a shell,
    /// editor, or `grep` merely mentioning the cache token does not count.
    func check(appName: String) -> (known: Bool, running: Bool) {
        load()
        guard known else { return (false, false) }
        let lower = appName.lowercased()
        let mapped = RunningAppMapping.ownerTokens(forName: appName)
        if !mapped.isEmpty {
            for proc in processes {
                for token in mapped where RunningAppMapping.lineContainsToken(proc.command, token) {
                    return (true, true)
                }
            }
        }
        let stop: Set<String> = ["com", "apple", "org", "net", "app", "cache"]
        let tokens = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 4 && !stop.contains($0) }
        for proc in processes {
            for name in proc.identityNames {
                if RunningAppMapping.lineContainsToken(name, lower) { return (true, true) }
                for token in tokens where RunningAppMapping.lineContainsToken(name, token) {
                    return (true, true)
                }
            }
            for name in proc.scriptNames {
                if name == lower || tokens.contains(name) { return (true, true) }
            }
        }
        return (true, false)
    }

    /// Mapping-only variant for categories whose owning bundle ids are
    /// enumerated and already mapped (browser caches): match the exact
    /// bundle id or its mapped process tokens without the broad fallback
    /// tokens (which for e.g. `company.thebrowser.Browser` would include
    /// generic `browser`). Own PID/ancestors are excluded like `check`.
    func checkMapped(name: String) -> (known: Bool, running: Bool) {
        load()
        guard known else { return (false, false) }
        let lower = name.lowercased()
        if processes.contains(where: { $0.command.contains(lower) }) { return (true, true) }
        for proc in processes {
            for token in RunningAppMapping.ownerTokens(forName: name)
            where RunningAppMapping.lineContainsToken(proc.command, token) {
                return (true, true)
            }
        }
        return (true, false)
    }
}

/// One parsed process-table row. `command` is lowercased; identity names
/// are derived only from the executable / `.app` bundle / recognized
/// interpreter script, never from ordinary argv arguments.
struct RunningProcess {
    let pid: Int?
    let ppid: Int?
    let command: String
    let identityNames: [String]
    let scriptNames: [String]

    /// Accept production rows (`pid ppid command`) and legacy fixture rows
    /// that contain only a command line (treated as having no known PID).
    static func parsePSLine(_ raw: String) -> RunningProcess? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(maxSplits: 2, whereSeparator: { $0 == " " || $0 == "\t" })
        var pid: Int? = nil
        var ppid: Int? = nil
        var command: String
        if parts.count >= 2, let p = Int(parts[0]), let pp = Int(parts[1]) {
            pid = p
            ppid = pp
            command = parts.count > 2 ? String(parts[2]) : ""
        } else {
            command = trimmed
        }
        let lower = command.lowercased()
        let (identity, scripts) = identityNames(for: lower)
        return RunningProcess(pid: pid, ppid: ppid, command: lower,
                              identityNames: identity, scriptNames: scripts)
    }

    private static func stripQuotes(_ s: String) -> String {
        guard s.count >= 2, let first = s.first, let last = s.last,
              (first == "\"" && last == "\"") || (first == "'" && last == "'") else { return s }
        return String(s.dropFirst().dropLast())
    }

    private static func legacyBasename(_ s: String) -> String {
        let trimmed = s.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty { return "/" }
        return String(trimmed.split(separator: "/").last ?? "")
    }

    private static func plausibleBundlePrefix(_ prefix: String) -> Bool {
        guard prefix.hasPrefix("/") else { return false }
        if prefix.contains("\"") || prefix.contains("'") { return false }
        let chars = Array(prefix)
        for i in chars.indices where chars[i] == " " || chars[i] == "\t" {
            var j = i + 1
            while j < chars.count, chars[j] == " " || chars[j] == "\t" { j += 1 }
            if j < chars.count, chars[j] == "/" || chars[j] == "\"" || chars[j] == "'" {
                return false
            }
        }
        return true
    }

    /// Interpreter families whose *script argument* we consider a process
    /// identity (narrow exact-name match only in `check`; `-c`/`-e` code
    /// strings and option values are never inspected).
    private static let interpreterFamilies: [String: (code: Set<String>, value: Set<String>)] = [
        "sh": (["-c"], ["-o"]),
        "bash": (["-c"], ["-o"]),
        "zsh": (["-c"], ["-o"]),
        "dash": (["-c"], ["-o"]),
        "fish": (["-c"], ["-o"]),
        "python": (["-c"], ["-m", "-W", "-X", "-Q"]),
        "python2": (["-c"], ["-m", "-W", "-X", "-Q"]),
        "python3": (["-c"], ["-m", "-W", "-X", "-Q"]),
        "node": (["-e", "--eval", "-p", "--print"], ["-r", "--require", "--import", "--loader"]),
        "nodejs": (["-e", "--eval", "-p", "--print"], ["-r", "--require", "--import", "--loader"]),
        "bun": (["-e", "--eval", "-p", "--print"], ["-r", "--require", "--import", "--loader"]),
        "ruby": (["-e", "-E", "-p", "-n"], ["-I", "-r", "-M"]),
        "perl": (["-e", "-E", "-p", "-n"], ["-I", "-M", "-m"]),
        "php": (["-r"], ["-c", "-d", "-z"]),
        "java": ([], ["-cp", "-classpath", "--class-path", "-p", "--module-path"]),
        "swift": ([], []),
        "osascript": (["-e"], []),
    ]

    private static func interpreterFamily(_ base: String) -> (code: Set<String>, value: Set<String>)? {
        if let exact = interpreterFamilies[base] { return exact }
        if base.hasPrefix("python") { return interpreterFamilies["python"] }
        return nil
    }

    private static func interpreterScriptName(_ command: String, argv0: String) -> String? {
        let base = legacyBasename(stripQuotes(argv0))
        guard let family = interpreterFamily(base) else { return nil }
        let tokens = command.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard tokens.count > 1 else { return nil }
        let isShell = ["sh", "bash", "zsh", "dash", "fish"].contains(base)
        var i = 1
        while i < tokens.count {
            let t = stripQuotes(tokens[i])
            if t.isEmpty { i += 1; continue }
            if t == "-" { return nil }
            if t == "--" {
                i += 1
                return i < tokens.count ? stripQuotes(tokens[i]) : nil
            }
            if family.code.contains(t) { return nil }
            if isShell, t.hasPrefix("-"), !t.hasPrefix("--"),
               t.dropFirst().contains("c") { return nil }
            if t.hasPrefix("-") {
                if !t.contains("="), family.value.contains(t) {
                    if base.hasPrefix("python"), t == "-m", i + 1 < tokens.count {
                        // `python -m module` names a module, not arbitrary argv.
                        return stripQuotes(tokens[i + 1])
                    }
                    i += 2
                } else {
                    i += 1
                }
                continue
            }
            return t
        }
        return nil
    }

    private static func identityNames(for lower: String) -> (identity: [String], scripts: [String]) {
        let tokens = lower.split(whereSeparator: { $0 == " " || $0 == "\t" })
        let firstRaw = tokens.first.map(String.init) ?? ""
        let argv0 = stripQuotes(firstRaw)
        var identity: [String] = []
        var scripts: [String] = []
        func addIdentity(_ s: String) {
            if !s.isEmpty, s != "/", !identity.contains(s) { identity.append(s) }
        }
        if !argv0.isEmpty {
            addIdentity(legacyBasename(argv0))
        }
        // `.app` bundle name only when the `.app` path belongs to argv0
        // (not an argument such as `open /Applications/Foo.app`). A shell
        // `-c` string with `/Applications/Foo.app` is rejected because the
        // prefix contains whitespace followed by a path/quote.
        if lower.hasPrefix("/") {
            var search = lower.startIndex
            while let r = lower.range(of: ".app", range: search..<lower.endIndex) {
                let after = r.upperBound
                let boundary = after == lower.endIndex || lower[after] == "/" || lower[after].isWhitespace
                if boundary {
                    let prefix = String(lower[..<r.lowerBound]) + ".app"
                    if plausibleBundlePrefix(prefix) {
                        addIdentity(legacyBasename(String(lower[..<r.lowerBound])))
                        break
                    }
                }
                search = lower.index(after: r.lowerBound)
            }
        }
        if !argv0.isEmpty, let script = interpreterScriptName(lower, argv0: argv0) {
            let name = legacyBasename(script)
            if !name.isEmpty, name != "/" {
                let stem = (name as NSString).deletingPathExtension
                if !scripts.contains(name) { scripts.append(name) }
                if !stem.isEmpty, !scripts.contains(stem) { scripts.append(stem) }
            }
        }
        return (identity, scripts)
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
        guard let info = checkBase(base) else { return }
        do {
            for name in try FileManager.default.contentsOfDirectory(atPath: base) where Discovery.isUDID(name) {
                let child = base + "/" + name
                guard let st = checkEntry(child, referenceDev: info.dev) else { continue }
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
        guard let info = checkBase(base) else { return }
        do {
            for name in try FileManager.default.contentsOfDirectory(atPath: base) {
                let child = base + "/" + name
                guard let st = checkEntry(child, referenceDev: info.dev) else { continue }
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
        guard let info = checkBase(base) else { return }
        do {
            for name in try FileManager.default.contentsOfDirectory(atPath: base) where !exclude.contains(name) {
                let child = base + "/" + name
                guard let st = checkEntry(child, referenceDev: info.dev) else { continue }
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
