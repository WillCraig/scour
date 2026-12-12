import Foundation
import Walker

struct WalkStats {
    var bytes: UInt64 = 0
    var fileCount: UInt64 = 0
    var newestMtime: Int64 = 0
    var errors: [String] = []
}

enum WalkerBridge {
    static func walk(path: String) -> WalkStats {
        var bytes: UInt64 = 0
        var files: UInt64 = 0
        var newest: Int64 = 0
        var errorsLen: UInt64 = 0
        let ptr = scour_walk(path, 0, &bytes, &files, &newest, &errorsLen)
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
