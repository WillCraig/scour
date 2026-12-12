import Foundation
import Walker

struct WalkStats {
    var bytes: UInt64 = 0
    var fileCount: UInt64 = 0
    var newestMtime: Int64 = 0
    var errors: [String] = []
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
        var bytes: UInt64 = 0
        var files: UInt64 = 0
        var newest: Int64 = 0
        var errorsLen: UInt64 = 0
        let ptr: UnsafeMutablePointer<CChar>?
        if let progress {
            let box = WalkerProgressBox(progress)
            let callback: scour_progress_fn = scourWalkerProgressThunk
            ptr = withExtendedLifetime(box) {
                scour_walk_progress(path, 0, callback, Unmanaged.passUnretained(box).toOpaque(), &bytes, &files, &newest, &errorsLen)
            }
        } else {
            ptr = scour_walk(path, 0, &bytes, &files, &newest, &errorsLen)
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
        return stats
    }
}
