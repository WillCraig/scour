import Darwin
import Foundation

// MARK: - Analyze (issue #10, minimum viable slice)
//
// Read-only disk-usage explorer over a single target path: the
// largest-paths tree as JSON (top-N bounded per level, depth bounded),
// plus a plain-text rendering of the same tree. Allocated-size
// accounting is the walker's: regular files and symlinks contribute
// their allocated blocks, directories contribute only the sum of
// their contents (the C++ walker never counts a directory's own
// blocks), and frontier directories at the depth limit are sized by
// `WalkerBridge.walk` itself so there is no second accounting method.
// Guards, inherited from the scan engine: symlinks are never followed,
// entries on a different device than the target are never crossed,
// and nothing outside the target is ever read. Analyze never deletes
// or modifies anything; `--apply` is rejected by the CLI parser.

struct AnalyzeNode {
    var name: String
    var path: String
    var bytes: UInt64
    var fileCount: UInt64
    var depth: Int
    /// "directory", "file", "symlink", or "other".
    var kind: String
    var children: [AnalyzeNode] = []
    var childrenTruncated: Bool = false
    var omittedChildren: Int = 0
    var omittedBytes: UInt64 = 0

    var isSymlink: Bool { kind == "symlink" }
}

/// Builds the bounded largest-paths tree for one target. Internal
/// nodes sum their (fully built) children; only nodes at the depth
/// frontier pay for a `WalkerBridge` subtree walk, so every file is
/// accounted once and with the walker's own semantics.
final class AnalyzeBuilder {
    let top: Int
    let maxDepth: Int
    let home: String
    private var rootDev: UInt64 = 0
    private(set) var errors: [ScourErrorEntry] = []
    private let excludedCollector = ExcludedCollector()
    var excluded: [ExcludedPath] { excludedCollector.all }

    init(top: Int, maxDepth: Int, home: String = ScourPaths.home()) {
        self.top = top
        self.maxDepth = maxDepth
        self.home = home
    }

    private func noteExcluded(_ path: String, _ reason: String) {
        excludedCollector.add(path, reason: reason)
    }

    private func nodeName(for path: String) -> String {
        if path == "/" { return "/" }
        return (path as NSString).lastPathComponent
    }

    func build(target: String) -> AnalyzeNode {
        let name = nodeName(for: target)
        if let refusal = MountGuard.analyzeTargetRefusalReason(target, home: home) {
            errors.append(ScourErrorEntry(path: target, message: refusal))
            return AnalyzeNode(name: name, path: target, bytes: 0, fileCount: 0, depth: 0, kind: "directory")
        }
        if ScourPaths.lstat(target) != nil {
            if let dev = MountGuard.deviceProbe(target).dev {
                rootDev = dev
            }
        }
        return buildNode(path: target, depth: 0)
    }

    private func kindFor(_ mode: UInt16) -> String {
        if mode == S_IFDIR { return "directory" }
        if mode == S_IFLNK { return "symlink" }
        if mode == S_IFREG { return "file" }
        return "other"
    }

    private func buildNode(path: String, depth: Int) -> AnalyzeNode {
        let name = nodeName(for: path)
        // Explicit CoreDevice protection: never read or size anything under
        // CoreDevice/DeviceFS, even if mount detection fails.
        if MountGuard.isCoreDevicePath(path, home: home) {
            noteExcluded(path, MountGuard.coreDeviceReason)
            return AnalyzeNode(name: name, path: path, bytes: 0, fileCount: 0, depth: depth, kind: "directory")
        }
        guard let st = ScourPaths.lstat(path) else {
            errors.append(ScourErrorEntry(path: path, message: "cannot stat path"))
            return AnalyzeNode(name: name, path: path, bytes: 0, fileCount: 0, depth: depth, kind: "other")
        }
        let mode = st.st_mode & S_IFMT
        // Fail-closed device boundary: unknown identity excludes without
        // counting; different device than target excludes without descending.
        guard let dev = MountGuard.deviceProbe(path).dev else {
            noteExcluded(path, MountGuard.unknownDeviceExclusionReason(path: path, home: home))
            return AnalyzeNode(name: name, path: path, bytes: 0, fileCount: 0, depth: depth, kind: kindFor(mode))
        }
        if dev != rootDev {
            noteExcluded(path, MountGuard.exclusionReason(path: path, home: home))
            return AnalyzeNode(name: name, path: path, bytes: 0, fileCount: 0, depth: depth, kind: kindFor(mode))
        }
        if mode == S_IFLNK {
            // Symlinks are never followed: the link itself is a leaf
            // with its own allocated size (walker semantics).
            return AnalyzeNode(name: name, path: path, bytes: UInt64(st.st_blocks) * 512,
                               fileCount: 0, depth: depth, kind: "symlink")
        }
        if mode == S_IFREG {
            return AnalyzeNode(name: name, path: path, bytes: UInt64(st.st_blocks) * 512,
                               fileCount: 1, depth: depth, kind: "file")
        }
        guard mode == S_IFDIR else {
            return AnalyzeNode(name: name, path: path, bytes: 0, fileCount: 0, depth: depth, kind: "other")
        }
        if depth >= maxDepth {
            // Frontier: the walker sizes the whole subtree with the
            // scan engine's accounting; the tree does not expand it.
            let stats = WalkerBridge.walk(path: path)
            for e in stats.errors {
                errors.append(ScourErrorEntry(path: e, message: "unreadable during walk"))
            }
            for ex in stats.excluded {
                noteExcluded(ex.path, ex.reason)
            }
            return AnalyzeNode(name: name, path: path, bytes: stats.bytes,
                               fileCount: stats.fileCount, depth: depth, kind: "directory")
        }
        let entries: [String]
        do {
            entries = try FileManager.default.contentsOfDirectory(atPath: path)
        } catch {
            errors.append(ScourErrorEntry(path: path, message: "cannot read directory: \(error.localizedDescription)"))
            return AnalyzeNode(name: name, path: path, bytes: 0, fileCount: 0, depth: depth, kind: "directory")
        }
        var childNodes: [AnalyzeNode] = []
        childNodes.reserveCapacity(entries.count)
        for entry in entries {
            let child = path == "/" ? "/" + entry : path + "/" + entry
            childNodes.append(buildNode(path: child, depth: depth + 1))
        }
        let totalBytes = childNodes.reduce(UInt64(0)) { $0 + $1.bytes }
        let totalFiles = childNodes.reduce(UInt64(0)) { $0 + $1.fileCount }
        // Largest first; byte-order path tie-break keeps output
        // deterministic across runs and implementations.
        let sorted = childNodes.sorted { a, b in
            if a.bytes != b.bytes { return a.bytes > b.bytes }
            return byteOrderLess(a.path, b.path)
        }
        let truncated = sorted.count > top
        let kept = truncated ? Array(sorted.prefix(top)) : sorted
        let omitted = truncated ? sorted.count - top : 0
        let omittedBytes = truncated ? sorted.dropFirst(top).reduce(UInt64(0)) { $0 + $1.bytes } : 0
        return AnalyzeNode(name: name, path: path, bytes: totalBytes, fileCount: totalFiles,
                           depth: depth, kind: "directory", children: kept,
                           childrenTruncated: truncated, omittedChildren: omitted, omittedBytes: omittedBytes)
    }
}

func analyzeNodeCount(_ node: AnalyzeNode) -> Int {
    1 + node.children.reduce(0) { $0 + analyzeNodeCount($1) }
}

func analyzeNodeJSON(_ node: AnalyzeNode) -> String {
    let childrenJSON = node.children.map(analyzeNodeJSON).joined(separator: ", ")
    return "{ \"name\": \(JSONOut.escape(node.name)), \"path\": \(JSONOut.escape(node.path)), \"bytes\": \(node.bytes), \"file_count\": \(node.fileCount), \"depth\": \(node.depth), \"kind\": \(JSONOut.escape(node.kind)), \"is_symlink\": \(node.isSymlink), \"children\": [\(childrenJSON)], \"children_truncated\": \(node.childrenTruncated), \"omitted_children\": \(node.omittedChildren), \"omitted_bytes\": \(node.omittedBytes) }"
}

func analyzeJSON(target: String, top: Int, maxDepth: Int, root: AnalyzeNode, errors: [ScourErrorEntry], excluded: [ExcludedPath]) -> String {
    let nodeJSON = analyzeNodeJSON(root)
    let errParts = errors.map { e in "{\"path\": \(JSONOut.escape(e.path)), \"message\": \(JSONOut.escape(e.message))}" }
    let exclParts = excluded.map { e in "{\"path\": \(JSONOut.escape(e.path)), \"reason\": \(JSONOut.escape(e.reason))}" }
    var lines: [String] = []
    lines.append("{")
    lines.append("  \"schema_version\": 1,")
    lines.append("  \"tool\": { \"name\": \"scour\", \"version\": \"0.1.0\", \"implementation\": \"swift-cpp\" },")
    lines.append("  \"command\": \"analyze\",")
    lines.append("  \"mode\": \"report\",")
    lines.append("  \"generated_at\": \(JSONOut.escape(JSONOut.nowRFC3339())),")
    lines.append("  \"target\": \(JSONOut.escape(target)),")
    lines.append("  \"top\": \(top),")
    lines.append("  \"depth\": \(maxDepth),")
    lines.append("  \"filters\": { \"top\": \(top), \"depth\": \(maxDepth) },")
    lines.append("  \"summary\": { \"total_bytes\": \(root.bytes), \"file_count\": \(root.fileCount), \"node_count\": \(analyzeNodeCount(root)), \"error_count\": \(errors.count) },")
    lines.append("  \"excluded_paths\": [\(exclParts.joined(separator: ", "))],")
    lines.append("  \"tree\": \(nodeJSON),")
    lines.append("  \"root\": \(nodeJSON),")
    lines.append("  \"errors\": [\(errParts.joined(separator: ", "))]")
    lines.append("}")
    return lines.joined(separator: "\n")
}

func humanAnalyzeNode(_ node: AnalyzeNode, indent: String, isLast: Bool, lines: inout [String]) {
    let branch = indent.isEmpty ? "" : (isLast ? "└── " : "├── ")
    let linkMark = node.isSymlink ? " [symlink]" : ""
    lines.append("\(indent)\(branch)\(node.name)\t\(HumanFormat.bytes(node.bytes))\t\(node.fileCount) files\tdepth \(node.depth)\t\(node.path)\(linkMark)")
    let childIndent = indent + (isLast ? "    " : "│   ")
    for (idx, child) in node.children.enumerated() {
        humanAnalyzeNode(child, indent: childIndent, isLast: idx == node.children.count - 1, lines: &lines)
    }
    if node.childrenTruncated {
        lines.append("\(childIndent)└── ... (\(node.omittedChildren) more, \(HumanFormat.bytes(node.omittedBytes)) omitted)")
    }
}

func humanAnalyze(target: String, top: Int, maxDepth: Int, root: AnalyzeNode, errors: [ScourErrorEntry], excluded: [ExcludedPath]) -> String {
    var lines: [String] = []
    lines.append("scour analyze (report)")
    lines.append("target: \(target)  top: \(top)  depth: \(maxDepth)")
    humanAnalyzeNode(root, indent: "", isLast: true, lines: &lines)
    lines.append("\(analyzeNodeCount(root)) nodes, \(HumanFormat.bytes(root.bytes)) total, \(root.fileCount) files")
    for ex in excluded { lines.append("excluded: \(ex.path) — \(ex.reason)") }
    for e in errors { lines.append("error: \(e.path): \(e.message)") }
    return lines.joined(separator: "\n")
}

/// Entry point for `scour analyze`. The config is validated like
/// scan/clean (an invalid config is a usage error, exit 2) but its
/// categories/protected rules play no part: analyze is a read-only
/// report over exactly the named target. Partial failures (unreadable
/// entries under the target) exit 1 with the tree still emitted.
func runAnalyze(json: Bool, targetRaw: String?, top: Int, maxDepth: Int, configPath: String) -> Int32 {
    do {
        _ = try ScourConfig.load(path: configPath)
    } catch let e as ConfigError {
        FileHandle.standardError.write(Data(("scour: \(e.message)\n").utf8))
        return 2
    } catch {
        FileHandle.standardError.write(Data("scour: config load failed: \(error.localizedDescription)\n".utf8))
        return 2
    }
    let target = ScourPaths.absolutize(targetRaw ?? ".")
    let home = ScourPaths.home()
    let builder = AnalyzeBuilder(top: top, maxDepth: maxDepth, home: home)
    let root = builder.build(target: target)
    let errors = builder.errors
    let excluded = builder.excluded
    if json {
        print(analyzeJSON(target: target, top: top, maxDepth: maxDepth, root: root, errors: errors, excluded: excluded))
    } else {
        print(humanAnalyze(target: target, top: top, maxDepth: maxDepth, root: root, errors: errors, excluded: excluded))
    }
    return errors.isEmpty ? 0 : 1
}
