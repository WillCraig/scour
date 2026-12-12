import Foundation

/// Engine binary discovery (issue #12 decision D4): explicit user
/// override → bundled helper (`Contents/Helpers/scour` in the .app) →
/// PATH-style search dirs. The app never runs anything it could not
/// find through this list, and the compatibility gate below verifies
/// version + v1.2 capabilities + schema before enabling any action.
enum EngineLocator {
    static let overrideDefaultsKey = "enginePathOverride"

    static func locate(overridePath: String?, bundledCandidates: [String], searchDirs: [String]) -> String? {
        var candidates: [String] = []
        if let overridePath, !overridePath.isEmpty {
            candidates.append(overridePath)
        }
        candidates.append(contentsOf: bundledCandidates)
        for dir in searchDirs where !dir.isEmpty {
            candidates.append(dir.hasSuffix("/") ? dir + "scour" : dir + "/scour")
        }
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    static func bundledCandidates(bundlePath: String) -> [String] {
        [
            bundlePath + "/Contents/Helpers/scour",
            bundlePath + "/Contents/MacOS/scour",
            bundlePath + "/scour",
        ]
    }

    static func defaultSearchDirs(environmentPath: String?, homeDir: String) -> [String] {
        var dirs: [String] = []
        if let environmentPath {
            dirs.append(contentsOf: environmentPath.split(separator: ":").map(String.init))
        }
        dirs += ["/opt/homebrew/bin", "/usr/local/bin", homeDir + "/.local/bin", homeDir + "/bin"]
        var seen = Set<String>()
        return dirs.filter { seen.insert($0).inserted }
    }
}

enum EngineAvailability: Equatable {
    case ready(path: String, version: String)
    case missing
    case incompatible(reason: String)
}

/// Compatibility gate: `--version` must identify a scour binary, its
/// `--help` must advertise the v1.2 `--progress`/`--selection-file`
/// contract, and `doctor --json` must speak schema_version 1. Any
/// failure leaves the app in a do-nothing state (S3 acceptance).
enum EngineGate {
    static func check(binary: String, makeClient: @Sendable (String) -> EngineClient) async -> EngineAvailability {
        let client = makeClient(binary)
        guard let version = try? await client.probeVersion(), !version.isEmpty else {
            return .incompatible(reason: "“\(binary)” did not report a scour version.")
        }
        let helpOK = (try? await client.probeHelpHasV12Capabilities()) ?? false
        guard helpOK else {
            return .incompatible(reason: "scour at \(binary) predates the v1.2 --progress/--selection-file contract. Rebuild or update the engine (schema_version 1 is not enough).")
        }
        do {
            _ = try await client.doctor()
        } catch {
            return .incompatible(reason: "Engine doctor check failed: \(describe(error))")
        }
        return .ready(path: binary, version: version)
    }

    static func describe(_ error: Error) -> String {
        if let e = error as? EngineError {
            switch e {
            case .launchFailed(let m): return m
            case .cancelled: return "cancelled"
            case .timedOut: return "timed out"
            case .schemaMismatch(let m): return m
            case .exitFailure(let code, let m): return "exit \(code): \(m)"
            }
        }
        return error.localizedDescription
    }
}
