import Darwin
import Foundation

/// One mounted/phantom path that was excluded from a walk or report. Excluded
/// paths are never descended into, never counted in any byte total, and never
/// deletion candidates; the reason is the plain-language explanation emitted
/// in human output and JSON `excluded_paths`.
struct ExcludedPath: Codable {
    var path: String
    var reason: String
}

struct DeviceProbe {
    var exists: Bool
    /// nil when the entry exists but its filesystem device identity could not
    /// be determined (fail closed: do not descend, do not count, no candidate).
    var dev: UInt64?
}

/// Issue #30: filesystem-mount and CoreDevice/DeviceFS safety boundary.
///
/// Every walk stays on its starting filesystem (`du -x` semantics). Device
/// identity is the filesystem `st_dev` probed with lstat, with test-only
/// synthetic overrides compiled behind `SCOUR_TEST_SEAMS`. If device identity
/// cannot be determined the path is excluded fail-closed. CoreDevice is a
/// named belt-and-suspenders exception: any path under
/// `$HOME/Library/Developer/CoreDevice` is never a deletion candidate in any
/// mode, even when mount detection fails, and DeviceFS is never walked.
///
/// Roots/targets on a foreign mount (a filesystem other than the user's home
/// filesystem) are refused by default with a clear error; there is no loose
/// opt-in override.
enum MountGuard {
    static let coreDeviceReason = "CoreDevice — paired-device mount, not Mac disk, excluded"
    static let mountReason = "mounted filesystem boundary — on a different device than the scanned filesystem; excluded, not walked (du -x semantics)"
    static let unknownDeviceReason = "device identity could not be determined — excluded fail-closed (not counted or descended)"

    static func coreDevicePath(home: String) -> String {
        ScourPaths.normalize(home + "/Library/Developer/CoreDevice")
    }

    /// Lexical, case-insensitive form used for the CoreDevice protection.
    /// Also collapses `/System/Volumes/Data` to `/` because that is the same
    /// Data-volume directory reached through a firmlink.
    private static func canonicalForCoreCheck(_ path: String) -> String {
        var p = ScourPaths.normalize(path)
        if p == "/System/Volumes/Data" { return "/" }
        if p.hasPrefix("/System/Volumes/Data/") {
            p = String(p.dropFirst("/System/Volumes/Data".count))
        }
        return p.lowercased()
    }

    static func isCoreDevicePath(_ path: String, home: String) -> Bool {
        let core = canonicalForCoreCheck(coreDevicePath(home: home))
        let p = canonicalForCoreCheck(path)
        return p == core || p.hasPrefix(core + "/")
    }

    static func isCoreDeviceBase(_ path: String, home: String) -> Bool {
        canonicalForCoreCheck(path) == canonicalForCoreCheck(coreDevicePath(home: home))
    }

    static func deviceProbe(_ path: String, recheck: Bool = false) -> DeviceProbe {
        guard let st = ScourPaths.lstat(path) else {
            return DeviceProbe(exists: false, dev: nil)
        }
        let norm = ScourPaths.normalize(path)
        if let ov = TestSeams.deviceOverride(for: norm, recheck: recheck) {
            switch ov {
            case .device(let d): return DeviceProbe(exists: true, dev: d)
            case .unknown: return DeviceProbe(exists: true, dev: nil)
            }
        }
        return DeviceProbe(exists: true, dev: UInt64(UInt32(bitPattern: st.st_dev)))
    }

    static func exclusionReason(path: String, home: String) -> String {
        if isCoreDevicePath(path, home: home) { return coreDeviceReason }
        return mountReason
    }

    static func unknownDeviceExclusionReason(path: String, home: String) -> String {
        if isCoreDevicePath(path, home: home) { return coreDeviceReason }
        return unknownDeviceReason
    }

    /// Refusal reason for a `scan`/`clean` root. Returns nil for a missing root
    /// (existing discovery reports that error) or for a valid root.
    static func scanRootRefusalReason(_ root: String, home: String, recheck: Bool = false) -> String? {
        let r = ScourPaths.normalize(root)
        let probe = deviceProbe(r, recheck: recheck)
        guard probe.exists else { return nil }
        if isCoreDevicePath(r, home: home), !isCoreDeviceBase(r, home: home) {
            return "refusing root \(r): \(coreDeviceReason)"
        }
        guard let dev = probe.dev else {
            return "refusing root \(r): \(unknownDeviceReason)"
        }
        guard let homeDev = deviceProbe(home, recheck: recheck).dev else {
            return "refusing root \(r): home filesystem device identity could not be determined — failing closed"
        }
        if r != "/", dev != homeDev {
            return "refusing root \(r): root is on a mounted filesystem separate from the home filesystem (foreign mount); failing closed"
        }
        return nil
    }

    /// Refusal reason for an `analyze` target. A missing target is left to the
    /// analyzer's own error; a target under CoreDevice that is not the
    /// CoreDevice base directory itself is refused, and the base directory is
    /// reported as excluded without being walked.
    static func analyzeTargetRefusalReason(_ target: String, home: String) -> String? {
        let t = ScourPaths.normalize(target)
        let probe = deviceProbe(t)
        guard probe.exists else { return nil }
        if isCoreDevicePath(t, home: home), !isCoreDeviceBase(t, home: home) {
            return "refusing analyze target \(t): \(coreDeviceReason)"
        }
        guard let dev = probe.dev else {
            return "refusing analyze target \(t): \(unknownDeviceReason)"
        }
        guard let homeDev = deviceProbe(home).dev else {
            return "refusing analyze target \(t): home filesystem device identity could not be determined — failing closed"
        }
        if t != "/", dev != homeDev {
            return "refusing analyze target \(t): target is on a mounted filesystem separate from the home filesystem (foreign mount); failing closed"
        }
        return nil
    }

    /// Candidate-level device boundary check used by SafetyEvaluator at scan
    /// time and again at deletion time (`recheck: true`).
    static func candidateDeviceRefusalReason(path: String, home: String, roots: [String], recheck: Bool) -> String? {
        let p = ScourPaths.normalize(path)
        if isCoreDevicePath(p, home: home) { return coreDeviceReason }
        let matchingRoots = roots
            .filter { ScourPaths.isInside(child: p, parent: $0) }
            .sorted { $0.count > $1.count }
        if let root = matchingRoots.first {
            let rp = deviceProbe(root, recheck: recheck)
            guard rp.exists, let rdev = rp.dev else {
                return "filesystem device identity unavailable for root \(root) — failing closed"
            }
            let pp = deviceProbe(p, recheck: recheck)
            guard pp.exists else {
                return "item path missing or device identity unavailable — failing closed"
            }
            guard let pdev = pp.dev else {
                return "\(unknownDeviceReason) at \(p)"
            }
            if pdev != rdev {
                return "\(mountReason) at \(p)"
            }
            return nil
        }
        guard let homeDev = deviceProbe(home, recheck: recheck).dev else {
            return "home filesystem device identity could not be determined — failing closed"
        }
        let pp = deviceProbe(p, recheck: recheck)
        guard pp.exists else {
            return "item path missing or device identity unavailable — failing closed"
        }
        guard let pdev = pp.dev else {
            return "\(unknownDeviceReason) at \(p)"
        }
        if pdev != homeDev {
            return "\(mountReason) at \(p)"
        }
        return nil
    }
}

/// Collects excluded paths once per scan/analyze, preserving deterministic
/// path order and de-duplicating identical path+reason pairs.
final class ExcludedCollector {
    private var entries: [String: String] = [:]
    func add(_ path: String, reason: String) {
        let p = ScourPaths.normalize(path)
        if entries[p] == nil { entries[p] = reason }
    }
    func add(_ excluded: [ExcludedPath]) {
        for e in excluded { add(e.path, reason: e.reason) }
    }
    func merged(with other: [ExcludedPath]) -> [ExcludedPath] {
        var map = entries
        for e in other {
            let p = ScourPaths.normalize(e.path)
            if map[p] == nil { map[p] = e.reason }
        }
        return map.keys.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }.map {
            ExcludedPath(path: $0, reason: map[$0] ?? MountGuard.mountReason)
        }
    }
    var all: [ExcludedPath] {
        entries.keys.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }.map {
            ExcludedPath(path: $0, reason: entries[$0] ?? MountGuard.mountReason)
        }
    }
}
