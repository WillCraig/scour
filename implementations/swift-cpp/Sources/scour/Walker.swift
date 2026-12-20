import Foundation
import Walker

struct WalkStats {
    var bytes: UInt64 = 0
    var fileCount: UInt64 = 0
    var newestMtime: Int64 = 0
    var errors: [String] = []
    /// Mount/device-boundary entries the walker refused to enter or count
    /// (issue #30). Reported with plain-language reasons, never counted.
    var excluded: [ExcludedPath] = []
}

/// Box carrying the Swift progress closure across the C callback. The
/// walk is synchronous, so an unretained pointer valid for the call
/// duration is safe; `withExtendedLifetime` pins it for the call.
final class WalkerProgressBox: @unchecked Sendable {
    let handler: @Sendable (UInt64, UInt64) -> Void
    init(_ handler: @escaping @Sendable (UInt64, UInt64) -> Void) { self.handler = handler }
}

private func scourWalkerProgressThunk(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?, bytes: UInt64, files: UInt64) {
    guard let ctx else { return }
    let box = Unmanaged<WalkerProgressBox>.fromOpaque(ctx).takeUnretainedValue()
    box.handler(bytes, files)
}

enum WalkerBridge {
    /// Walk `path`. When `progress` is given and non-nil, it is invoked
    /// (throttled, from walker threads) with cumulative within-walk
    /// bytes/files for long walks; see `scour_walk_progress`.
    static func walk(path: String, progress: (@Sendable (UInt64, UInt64) -> Void)? = nil) -> WalkStats {
        let home = ScourPaths.home()
        // Defense in depth: never walk anything under CoreDevice/DeviceFS,
        // even if a caller skipped discovery-level checks.
        if MountGuard.isCoreDevicePath(path, home: home) {
            var stats = WalkStats()
            stats.excluded = [ExcludedPath(path: ScourPaths.normalize(path), reason: MountGuard.coreDeviceReason)]
            return stats
        }
        var bytes: UInt64 = 0
        var files: UInt64 = 0
        var newest: Int64 = 0
        var errorsLen: UInt64 = 0
        var excludedPtr: UnsafeMutablePointer<CChar>? = nil
        var excludedLen: UInt64 = 0
        let overrideString = TestSeams.walkerOverrideString()
        let ptr: UnsafeMutablePointer<CChar>?
        if let progress {
            let box = WalkerProgressBox(progress)
            let callback: scour_progress_fn = scourWalkerProgressThunk
            ptr = withExtendedLifetime(box) { () -> UnsafeMutablePointer<CChar>? in
                if let overrideString {
                    return overrideString.withCString { ov in
                        scour_walk_ex(path, 0, callback, Unmanaged.passUnretained(box).toOpaque(), ov,
                                      &bytes, &files, &newest, &errorsLen, &excludedPtr, &excludedLen)
                    }
                }
                return scour_walk_ex(path, 0, callback, Unmanaged.passUnretained(box).toOpaque(), nil,
                                     &bytes, &files, &newest, &errorsLen, &excludedPtr, &excludedLen)
            }
        } else {
            if let overrideString {
                ptr = overrideString.withCString { ov in
                    scour_walk_ex(path, 0, nil, nil, ov,
                                  &bytes, &files, &newest, &errorsLen, &excludedPtr, &excludedLen)
                }
            } else {
                ptr = scour_walk_ex(path, 0, nil, nil, nil,
                                    &bytes, &files, &newest, &errorsLen, &excludedPtr, &excludedLen)
            }
        }
        var stats = WalkStats(bytes: bytes, fileCount: files, newestMtime: newest)
        if let ptr {
            let buf = UnsafeBufferPointer(start: ptr, count: Int(errorsLen))
            var current: [UInt8] = []
            for byte in buf {
                if byte == 0 {
                    if current.isEmpty { break }
                    stats.errors.append(String(decoding: current, as: UTF8.self))
                    current = []
                } else {
                    current.append(UInt8(bitPattern: byte))
                }
            }
            free(ptr)
        }
        if let excludedPtr {
            let buf = UnsafeBufferPointer(start: excludedPtr, count: Int(excludedLen))
            var current: [UInt8] = []
            for byte in buf {
                if byte == 0 {
                    if current.isEmpty { break }
                    let raw = String(decoding: current, as: UTF8.self)
                    current = []
                    let parts = raw.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
                    if parts.count == 2 {
                        let code = String(parts[0])
                        let p = String(parts[1])
                        let reason: String
                        if code == "unknown-device" {
                            reason = MountGuard.unknownDeviceExclusionReason(path: p, home: home)
                        } else {
                            reason = MountGuard.exclusionReason(path: p, home: home)
                        }
                        stats.excluded.append(ExcludedPath(path: ScourPaths.normalize(p), reason: reason))
                    }
                } else {
                    current.append(UInt8(bitPattern: byte))
                }
            }
            free(excludedPtr)
        }
        return stats
    }
}
