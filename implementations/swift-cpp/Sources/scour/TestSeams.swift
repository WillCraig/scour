import Foundation

/// Fixture-only environment overrides (`SCOUR_SIMCTL`, `SCOUR_PS`,
/// `SCOUR_FAKE_RUNNING_APPS`, `SCOUR_TEST_APP_DIRS`,
/// `SCOUR_FAKE_RUNNING_BROWSERS`, `SCOUR_TMUTIL`, `SCOUR_GIT`, ...).
///
/// These are compiled into the binary only when it is built for contract
/// tests with `-Xswiftc -DSCOUR_TEST_SEAMS`. Production release builds
/// ignore them, so an inherited environment variable can never disable a
/// safety check (for example pointing `SCOUR_PS` at a helper that prints
/// nothing, or making a running browser look idle).
///
/// Mount-guard seams (issue #30):
/// - `SCOUR_FAKE_DEVICE_OVERRIDES`: `;`-separated `prefix=value` entries.
///   `value` is an unsigned integer synthetic device id or `unknown` (device
///   identity unavailable). Longest component-boundary prefix wins. Used to
///   simulate a mount/device-id change without real mounts.
/// - `SCOUR_FAKE_DEVICE_RECHECK_OVERRIDES`: same format, applied only when a
///   deletion-time safety re-check probes device identity (`recheck: true`),
///   so tests can prove a device change between scan and deletion is refused.
/// Trash seam:
/// - `SCOUR_TRASH_DIR`: directory trashed items are moved into instead of
///   the real user Trash (via `FileManager.trashItem`, which ignores
///   `$HOME`). In seam builds without it, `$HOME/.Trash` is used, so
///   fixture runs with a fake HOME never touch the real Trash.
///   Production builds ignore the variable and always use `trashItem`.
/// Git-tracked-path seam:
/// - `SCOUR_GIT`: executable used as `git` by tests (e.g. a wrapper that fails
///   `ls-files` or flips a repo between scan and deletion), letting tests
///   prove git-error fail-closed and deletion-time re-checks without touching
///   real repos. Production builds ignore it like every other seam.
enum TestSeams {
    static func env(_ name: String) -> String? {
        #if SCOUR_TEST_SEAMS
        return ProcessInfo.processInfo.environment[name]
        #else
        _ = name
        return nil
        #endif
    }

    enum DeviceOverrideValue {
        case device(UInt64)
        case unknown
    }

    struct DeviceOverride {
        var prefix: String
        var value: DeviceOverrideValue
    }

    private static func parseDeviceOverrides(_ raw: String?) -> [DeviceOverride] {
        guard let raw, !raw.isEmpty else { return [] }
        var out: [DeviceOverride] = []
        for part in raw.split(separator: ";", omittingEmptySubsequences: true) {
            let s = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = s.firstIndex(of: "=") else { continue }
            let prefixRaw = String(s[..<eq]).trimmingCharacters(in: .whitespaces)
            let valRaw = String(s[s.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !prefixRaw.isEmpty else { continue }
            let prefix = ScourPaths.normalize(ScourPaths.absolutize(prefixRaw))
            if valRaw.lowercased() == "unknown" {
                out.append(DeviceOverride(prefix: prefix, value: .unknown))
            } else if let d = UInt64(valRaw) {
                out.append(DeviceOverride(prefix: prefix, value: .device(d)))
            }
        }
        return out
    }

    static func deviceOverrides(recheck: Bool) -> [DeviceOverride] {
        #if SCOUR_TEST_SEAMS
        var specs = parseDeviceOverrides(ProcessInfo.processInfo.environment["SCOUR_FAKE_DEVICE_OVERRIDES"])
        if recheck {
            specs.append(contentsOf: parseDeviceOverrides(ProcessInfo.processInfo.environment["SCOUR_FAKE_DEVICE_RECHECK_OVERRIDES"]))
        }
        return specs
        #else
        _ = recheck
        return []
        #endif
    }

    static func deviceOverride(for path: String, recheck: Bool) -> DeviceOverrideValue? {
        let specs = deviceOverrides(recheck: recheck)
        guard !specs.isEmpty else { return nil }
        let p = ScourPaths.normalize(path)
        var best: DeviceOverride? = nil
        for spec in specs {
            let matches = p == spec.prefix || spec.prefix == "/" || p.hasPrefix(spec.prefix + "/")
            guard matches else { continue }
            if best == nil || spec.prefix.count >= best!.prefix.count {
                best = spec
            }
        }
        return best?.value
    }

    /// Serialized `prefix=value` form passed to the C++ walker (compiled-in
    /// seam state only; production passes nil because deviceOverrides is
    /// empty without SCOUR_TEST_SEAMS).
    static func walkerOverrideString() -> String? {
        let specs = deviceOverrides(recheck: false)
        guard !specs.isEmpty else { return nil }
        return specs.map { spec in
            switch spec.value {
            case .device(let d): return "\(spec.prefix)=\(d)"
            case .unknown: return "\(spec.prefix)=unknown"
            }
        }.joined(separator: ";")
    }
}
