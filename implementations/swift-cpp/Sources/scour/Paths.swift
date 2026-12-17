import Darwin
import Foundation

enum ScourPaths {
    /// Home directory: `$HOME` when set (so tests/fixtures can point it at a
    /// fake home), otherwise the passwd entry via Foundation.
    static func home() -> String {
        if let env = ProcessInfo.processInfo.environment["HOME"], !env.isEmpty {
            return normalize(env)
        }
        return normalize(FileManager.default.homeDirectoryForCurrentUser.path)
    }

    static func expandTilde(_ path: String) -> String {
        let h = home()
        if path == "~" { return h }
        if path.hasPrefix("~/") { return normalize(h + String(path.dropFirst(1))) }
        return path
    }

    static func absolutize(_ path: String) -> String {
        var p = expandTilde(path)
        if !p.hasPrefix("/") {
            let cwd = FileManager.default.currentDirectoryPath
            p = cwd + "/" + p
        }
        return normalize(p)
    }

    /// Lexical normalization: collapse `.`/`..`/duplicate slashes without
    /// resolving symlinks (symlink resolution must never change a path's
    /// meaning for safety checks).
    static func normalize(_ path: String) -> String {
        var parts: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(String(part))
        }
        // macOS reports /tmp and /var paths with a /private prefix (e.g.
        // `git worktree list` under a $TMPDIR fixture). /private/tmp and
        // /private/var are the same directories as /tmp and /var, so drop
        // the prefix or scope/containment comparisons silently miss.
        if parts.count > 1, parts[0] == "private", (parts[1] == "tmp" || parts[1] == "var") {
            parts.removeFirst()
        }
        return "/" + parts.joined(separator: "/")
    }

    static func basename(of path: String) -> String {
        let n = normalize(path)
        if n == "/" { return "/" }
        return String(n.split(separator: "/").last ?? "")
    }

    static func parent(of path: String) -> String {
        let n = normalize(path)
        if n == "/" { return "/" }
        if let idx = n.lastIndex(of: "/"), idx != n.startIndex {
            return String(n[..<idx])
        }
        return "/"
    }

    static func isInside(child: String, parent: String) -> Bool {
        let c = normalize(child)
        let p = normalize(parent)
        return c == p || c.hasPrefix(p == "/" ? "/" : p + "/")
    }

    static func lstat(_ path: String) -> stat? {
        var st = stat()
        if Darwin.lstat(path, &st) != 0 { return nil }
        return st
    }

    static func isSymlink(_ path: String) -> Bool {
        guard let st = lstat(path) else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    static func isDirectory(_ path: String) -> Bool {
        guard let st = lstat(path) else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    static func exists(_ path: String) -> Bool {
        lstat(path) != nil
    }
}

struct ScourErrorEntry: Codable {
    var path: String
    var message: String
}
