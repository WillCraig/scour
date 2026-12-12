import Foundation
import XCTest
@testable import ScourMenuBar

final class StoresTests: XCTestCase {
    func testAuditRoundTripAndCorruptLineTolerance() throws {
        let dir = try StubEngine.makeTempDir(testName: "stores-audit")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = AppPaths(supportDir: dir.appendingPathComponent("support", isDirectory: true))
        let store = AuditStore(paths: paths)

        XCTAssertEqual(store.loadEntries().count, 0)

        let e1 = AuditEntry(id: "1", timestamp: "2026-12-12T00:00:00Z", partial: false, freedBytes: 4096,
                            deleted: [AuditItem(path: "/a/.build", category: "swift-build", bytes: 4096, bytesFreed: 4096, verdict: "deleted", reason: nil)],
                            failed: [], skipped: [])
        let e2 = AuditEntry(id: "2", timestamp: "2026-12-12T01:00:00Z", partial: true, freedBytes: 0,
                            deleted: [], failed: [],
                            skipped: [AuditItem(path: "/b", category: nil, bytes: 0, bytesFreed: 0, verdict: "skipped_unsafe", reason: "dirty")])
        try store.append(e1)
        try store.append(e2)
        XCTAssertEqual(store.loadEntries().map(\.id), ["1", "2"])
        XCTAssertEqual(store.loadEntries().first?.deleted.first?.bytesFreed, 4096)

        // A torn/corrupt line must not brick loading the good entries.
        let handle = try FileHandle(forWritingTo: paths.auditFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"not\":\"an entry\"}\n".utf8))
        try? handle.close()
        XCTAssertEqual(store.loadEntries().map(\.id), ["1", "2"])
    }

    func testLastScanRoundTrip() throws {
        let dir = try StubEngine.makeTempDir(testName: "stores-lastscan")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = AppPaths(supportDir: dir.appendingPathComponent("support", isDirectory: true))
        let store = LastScanStore(paths: paths)
        XCTAssertNil(store.load())

        let json = """
        {"schema_version":1,"tool":{"name":"scour","version":"0.1.0","implementation":"swift-cpp"},
        "command":"scan","mode":"report","generated_at":"2026-12-12T00:00:00Z",
        "summary":{"item_count":3,"total_bytes":7680,"reclaimable_bytes":6144,"skipped_bytes":1536,"freed_bytes":0},"items":[],"errors":[]}
        """
        let result = try JSONDecoder().decode(ScanResult.self, from: Data(json.utf8))
        let record = LastScanRecord(result: result)
        try store.save(record)
        XCTAssertEqual(store.load(), record)
    }

    func testSelectionFileRoundTrip() throws {
        let dir = try StubEngine.makeTempDir(testName: "stores-selection")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = AppPaths(supportDir: dir.appendingPathComponent("support", isDirectory: true))
        let store = AuditStore(paths: paths)
        let spec = SelectionFileSpec(paths: ["/a/.build", "/b/node_modules"])
        let url = try store.writeSelectionFile(spec: spec, timestamp: "2026-12-12T00-00-00Z")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let decoded = try JSONDecoder().decode(SelectionFileSpec.self, from: Data(contentsOf: url))
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertEqual(decoded.paths, ["/a/.build", "/b/node_modules"])
        XCTAssertNil(decoded.categories)
    }
}
