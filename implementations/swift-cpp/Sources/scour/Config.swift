import Foundation

struct ScourConfig {
    var roots: [String] = []
    var protectedPaths: [String] = []
    var scratchDirs: [String] = []
    var includeGlobalCaches: Bool = false
    var gitWorktreeDays: Int = 14
    var scratchCloneDays: Int = 14
    var freshBuildDays: Int = 1
    var simulatorDays: Int = 7
    var xctestDeviceDays: Int = 7
    var deviceSupportDays: Int = 30
    var libraryCachesDays: Int = 14
    var libraryLogsDays: Int = 30
    var disabledCategories: [String] = []

    static func defaults(home: String) -> ScourConfig {
        ScourConfig(
            roots: [home + "/Developer"],
            protectedPaths: [],
            scratchDirs: [home + "/Developer/t3-runs"],
            includeGlobalCaches: false,
            gitWorktreeDays: 14,
            scratchCloneDays: 14,
            freshBuildDays: 1,
            simulatorDays: 7,
            xctestDeviceDays: 7,
            deviceSupportDays: 30,
            libraryCachesDays: 14,
            libraryLogsDays: 30,
            disabledCategories: []
        )
    }

    /// Load config. Missing file => defaults. Malformed file => throw
    /// (callers turn that into exit 2, except `doctor` which reports it).
    static func load(path: String) throws -> ScourConfig {
        let home = ScourPaths.home()
        var cfg = defaults(home: home)
        guard FileManager.default.fileExists(atPath: path) else { return cfg }
        let text: String
        do {
            text = try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            throw ConfigError(message: "cannot read config \(path): \(error.localizedDescription)")
        }
        try cfg.apply(text: text, path: path)
        return cfg
    }

    mutating func apply(text: String, path: String) throws {
        let home = ScourPaths.home()
        var section = ""
        var seenKeys = Set<String>()
        let lines = text.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            i += 1
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") {
                guard line.hasSuffix("]"), line.count >= 3 else {
                    throw ConfigError(message: "invalid config \(path): malformed section header '\(line)'")
                }
                section = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                continue
            }
            // key = value (value may span lines for arrays)
            guard let eq = line.firstIndex(of: "=") else {
                throw ConfigError(message: "invalid config \(path): expected key = value, got '\(line)'")
            }
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if key.isEmpty {
                throw ConfigError(message: "invalid config \(path): empty key")
            }
            if value.hasPrefix("[") && !value.hasSuffix("]") {
                while i < lines.count {
                    let cont = lines[i].trimmingCharacters(in: .whitespaces)
                    i += 1
                    value += " " + ScourConfig.stripComment(cont)
                    if cont.contains("]") { break }
                }
                if !value.contains("]") {
                    throw ConfigError(message: "invalid config \(path): unterminated array for '\(key)'")
                }
            }
            value = ScourConfig.stripComment(value).trimmingCharacters(in: .whitespaces)
            let dedupKey = section + "." + key
            if seenKeys.contains(dedupKey) {
                throw ConfigError(message: "invalid config \(path): duplicate key '\(key)'")
            }
            seenKeys.insert(dedupKey)
            switch (section, key) {
            case ("", "roots"):
                roots = try parseStringArray(value, path: path).map { ScourPaths.absolutize($0) }
            case ("", "protected"):
                protectedPaths = try parseStringArray(value, path: path).map { ScourPaths.absolutize($0) }
            case ("", "scratch_dirs"):
                scratchDirs = try parseStringArray(value, path: path).map { ScourPaths.absolutize($0) }
            case ("", "include_global_caches"):
                includeGlobalCaches = try parseBool(value, path: path, key: key)
            case ("age", "git_worktree_days"):
                gitWorktreeDays = try parseInt(value, path: path, key: key)
            case ("age", "scratch_clone_days"):
                scratchCloneDays = try parseInt(value, path: path, key: key)
            case ("age", "fresh_build_days"):
                freshBuildDays = try parseInt(value, path: path, key: key)
            case ("age", "simulator_days"):
                simulatorDays = try parseInt(value, path: path, key: key)
            case ("age", "xctest_device_days"):
                xctestDeviceDays = try parseInt(value, path: path, key: key)
            case ("age", "device_support_days"):
                deviceSupportDays = try parseInt(value, path: path, key: key)
            case ("age", "library_caches_days"):
                libraryCachesDays = try parseInt(value, path: path, key: key)
            case ("age", "library_logs_days"):
                libraryLogsDays = try parseInt(value, path: path, key: key)
            case ("categories", "disabled"):
                disabledCategories = try parseStringArray(value, path: path)
            default:
                // Unknown keys/sections are ignored, but the value must still
                // be a plausible scalar/array so garbage fails loudly.
                _ = try parseLooseValue(value, path: path)
            }
        }
        _ = home
        _ = lines
    }

    static func stripCommentPublic(_ s: String) -> String { ScourConfig.stripComment(s) }

    static func stripComment(_ s: String) -> String {
        var inString = false
        var escaped = false
        for (idx, ch) in s.enumerated() {
            if escaped { escaped = false; continue }
            if ch == "\\" && inString { escaped = true; continue }
            if ch == "\"" { inString.toggle(); continue }
            if ch == "#" && !inString {
                return String(s[..<s.index(s.startIndex, offsetBy: idx)])
            }
        }
        return s
    }

    func parseInt(_ value: String, path: String, key: String) throws -> Int {
        guard let v = Int(value), v >= 0 else {
            throw ConfigError(message: "invalid config \(path): '\(key)' must be a non-negative integer, got '\(value)'")
        }
        return v
    }

    func parseBool(_ value: String, path: String, key: String) throws -> Bool {
        switch value {
        case "true": return true
        case "false": return false
        default:
            throw ConfigError(message: "invalid config \(path): '\(key)' must be true or false, got '\(value)'")
        }
    }

    func parseStringArray(_ value: String, path: String) throws -> [String] {
        let v = value.trimmingCharacters(in: .whitespaces)
        guard v.hasPrefix("[") && v.hasSuffix("]") else {
            throw ConfigError(message: "invalid config \(path): expected string array, got '\(value)'")
        }
        let inner = String(v.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        if inner.isEmpty { return [] }
        var result: [String] = []
        var rest = inner[...]
        while true {
            rest = rest.drop(while: { $0 == " " || $0 == "\t" || $0 == "\n" })
            guard rest.hasPrefix("\"") else {
                throw ConfigError(message: "invalid config \(path): expected quoted string in array '\(value)'")
            }
            var out = ""
            var idx = rest.index(after: rest.startIndex)
            var closed = false
            while idx < rest.endIndex {
                let ch = rest[idx]
                if ch == "\\" {
                    let next = rest.index(after: idx)
                    guard next < rest.endIndex else { break }
                    let nch = rest[next]
                    switch nch {
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    case "\"": out.append("\"")
                    case "\\": out.append("\\")
                    default: out.append(nch)
                    }
                    idx = rest.index(after: next)
                    continue
                }
                if ch == "\"" { closed = true; idx = rest.index(after: idx); break }
                out.append(ch)
                idx = rest.index(after: idx)
            }
            guard closed else {
                throw ConfigError(message: "invalid config \(path): unterminated string in '\(value)'")
            }
            result.append(out)
            rest = rest[idx...]
            rest = rest.drop(while: { $0 == " " || $0 == "\t" || $0 == "\n" })
            if rest.isEmpty { break }
            guard rest.hasPrefix(",") else {
                throw ConfigError(message: "invalid config \(path): expected ',' in array '\(value)'")
            }
            rest = rest.dropFirst()
            rest = rest.drop(while: { $0 == " " || $0 == "\t" || $0 == "\n" })
            if rest.isEmpty { break } // trailing comma
        }
        return result
    }

    func parseLooseValue(_ value: String, path: String) throws {
        if value.hasPrefix("[") { _ = try parseStringArray(value, path: path); return }
        if value.hasPrefix("\"") {
            _ = try parseStringArray("[" + value + "]", path: path); return
        }
        if Int(value) != nil || value == "true" || value == "false" { return }
        throw ConfigError(message: "invalid config \(path): unrecognized value '\(value)'")
    }
}

struct ConfigError: Error {
    var message: String
}
