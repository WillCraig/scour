import Foundation

/// Explicit non-interactive clean selection (SPEC "Selection"):
/// `{ "schema_version": 1, "paths": [...], "categories": [...] }` from a
/// selection file, merged with any repeatable `--path` values. At least
/// one of the two keys must be present in a selection file. Malformed
/// input throws `SelectionError`; callers exit `2` having deleted
/// nothing (parsing happens before any discovery or deletion).
struct Selection {
    /// Normalized absolute paths, deduplicated, first-seen order.
    var paths: [String] = []
    var pathSet: Set<String> = []
    var categories: [Category] = []

    var isPresent: Bool { true }

    mutating func addPath(_ raw: String) {
        let p = ScourPaths.normalize(ScourPaths.absolutize(raw))
        if pathSet.insert(p).inserted { paths.append(p) }
    }

    mutating func addCategory(_ c: Category) {
        if !categories.contains(c) { categories.append(c) }
    }

    /// Returns nil when no selection was requested at all (neither a
    /// selection file nor any `--path`). Throws on malformed input.
    static func load(filePath: String?, extraPaths: [String]) throws -> Selection? {
        guard filePath != nil || !extraPaths.isEmpty else { return nil }
        var sel = Selection()
        if let filePath {
            let abs = ScourPaths.absolutize(filePath)
            let data: Data
            do {
                data = try Data(contentsOf: URL(fileURLWithPath: abs))
            } catch {
                throw SelectionError(message: "cannot read selection file \(abs): \(error.localizedDescription)")
            }
            sel = try parse(data: data, path: abs)
        }
        for p in extraPaths { sel.addPath(p) }
        return sel
    }

    static func parse(data: Data, path: String) throws -> Selection {
        let obj: Any
        do {
            obj = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw SelectionError(message: "invalid selection file \(path): not valid JSON (\(error.localizedDescription))")
        }
        guard let dict = obj as? [String: Any] else {
            throw SelectionError(message: "invalid selection file \(path): top level must be a JSON object")
        }
        guard let version = dict["schema_version"] as? NSNumber, version.doubleValue == 1 else {
            throw SelectionError(message: "invalid selection file \(path): schema_version must be 1")
        }
        let hasPaths = dict["paths"] != nil
        let hasCategories = dict["categories"] != nil
        guard hasPaths || hasCategories else {
            throw SelectionError(message: "invalid selection file \(path): must contain \"paths\" and/or \"categories\"")
        }
        var sel = Selection()
        if hasPaths {
            guard let arr = dict["paths"] as? [Any] else {
                throw SelectionError(message: "invalid selection file \(path): \"paths\" must be an array of strings")
            }
            for el in arr {
                guard let s = el as? String, !s.isEmpty else {
                    throw SelectionError(message: "invalid selection file \(path): \"paths\" entries must be non-empty strings")
                }
                sel.addPath(s)
            }
        }
        if hasCategories {
            guard let arr = dict["categories"] as? [Any] else {
                throw SelectionError(message: "invalid selection file \(path): \"categories\" must be an array of strings")
            }
            for el in arr {
                guard let s = el as? String else {
                    throw SelectionError(message: "invalid selection file \(path): \"categories\" entries must be strings")
                }
                guard let cat = Category(rawValue: s) else {
                    throw SelectionError(message: "invalid selection file \(path): unknown category '\(s)'")
                }
                sel.addCategory(cat)
            }
        }
        return sel
    }
}

struct SelectionError: Error {
    var message: String
}
