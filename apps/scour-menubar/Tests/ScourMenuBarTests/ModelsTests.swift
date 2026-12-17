import XCTest
@testable import ScourMenuBar

final class ModelsTests: XCTestCase {
    func testScanResultDecoding() throws {
        let json = """
        {"schema_version":1,"tool":{"name":"scour","version":"0.1.0","implementation":"swift-cpp"},
        "command":"scan","mode":"report","generated_at":"2026-12-12T00:00:00Z",
        "roots":["/Users/test/Developer"],
        "filters":{"categories":["swift-build"],"older_than_days":0,"include_global_caches":false,
                   "selection":{"paths":["/Users/test/Developer/a/.build"],"categories":["swift-build"]}},
        "summary":{"item_count":2,"total_bytes":6144,"reclaimable_bytes":4096,"skipped_bytes":2048,"freed_bytes":0,
                   "by_category":{"swift-build":{"item_count":2,"bytes":6144}},"by_scope":{"root":{"item_count":2,"bytes":6144}}},
        "items":[
          {"path":"/Users/test/Developer/clean/.build","category":"swift-build","bytes":4096,"file_count":10,"age_days":40,"safe":true,"reason":"ok","scope":"root","selected":true},
          {"path":"/Users/test/Developer/measure/.build","category":"swift-build","bytes":2048,"file_count":5,"age_days":-1,"safe":false,"reason":"protected by config rule /Users/test/Developer/measure","scope":"root","prune_only":false}
        ],"errors":[]}
        """
        let result = try JSONDecoder().decode(ScanResult.self, from: Data(json.utf8))
        XCTAssertTrue(result.isSchemaCompatible)
        XCTAssertEqual(result.summary.reclaimableBytes, 4096)
        XCTAssertEqual(result.summary.byCategory?["swift-build"]?.bytes, 6144)
        XCTAssertEqual(result.filters?.selection?.categories, ["swift-build"])
        let items = result.items
        XCTAssertEqual(items[0].displayPath, "clean/.build")
        XCTAssertTrue(items[0].safe)
        XCTAssertEqual(items[0].selected, true)
        XCTAssertFalse(items[1].isProtected == false) // protected reason prefix
        XCTAssertTrue(items[1].isProtected)
        XCTAssertEqual(items[1].ageDays, -1)
        XCTAssertEqual(ScanSummary.countedBytes(of: items), 6144)
    }

    func testSchemaMismatchScanResult() throws {
        let json = """
        {"schema_version":99,"tool":{"name":"scour","version":"9","implementation":"x"},
        "command":"scan","mode":"report","summary":{"item_count":0,"total_bytes":0,"reclaimable_bytes":0,"skipped_bytes":0,"freed_bytes":0},"items":[]}
        """
        let result = try JSONDecoder().decode(ScanResult.self, from: Data(json.utf8))
        XCTAssertFalse(result.isSchemaCompatible)
    }

    func testProgressEventParsing() {
        let progress = ProgressEvent.parse(line: #"{"schema_version":1,"event":"progress","command":"scan","mode":"report","phase":"size","items_scanned":12,"bytes_found":4096,"current_path":"/Users/test/Developer/proj","percent":42.5,"current_bytes":1024,"current_files":7}"#)
        XCTAssertEqual(progress?.kind, .progress)
        XCTAssertEqual(progress?.itemsScanned, 12)
        XCTAssertEqual(progress?.percent, 42.5)
        XCTAssertEqual(progress?.currentBytes, 1024)

        let deleted = ProgressEvent.parse(line: #"{"schema_version":1,"event":"item_deleted","command":"clean","mode":"apply","phase":"delete","items_scanned":4,"bytes_found":7680,"current_path":"/Users/test/Developer","percent":50,"path":"/a/.build","category":"swift-build","bytes":4096,"bytes_freed":4096,"verdict":"deleted"}"#)
        XCTAssertEqual(deleted?.kind, .itemDeleted)
        XCTAssertEqual(deleted?.bytesFreed, 4096)
        XCTAssertEqual(deleted?.verdict, "deleted")

        let done = ProgressEvent.parse(line: #"{"schema_version":1,"event":"clean_completed","command":"clean","mode":"apply","phase":"done","items_scanned":4,"bytes_found":7680,"current_path":null,"percent":100,"item_count":4,"total_bytes":7680,"reclaimable_bytes":6144,"skipped_bytes":1536,"freed_bytes":4096,"deleted_count":1}"#)
        XCTAssertEqual(done?.kind, .cleanCompleted)
        XCTAssertTrue(done?.isTerminal == true)
        XCTAssertEqual(done?.freedBytes, 4096)

        let noPercent = ProgressEvent.parse(line: #"{"schema_version":1,"event":"progress","command":"scan","mode":"report","phase":"discover","items_scanned":0,"bytes_found":0,"current_path":"/x","percent":null}"#)
        XCTAssertNil(noPercent?.percent)
        XCTAssertEqual(noPercent?.currentPath, "/x")
    }

    func testProgressEventParsingRejectsGarbage() {
        XCTAssertNil(ProgressEvent.parse(line: "not json"))
        XCTAssertNil(ProgressEvent.parse(line: ""))
        XCTAssertNil(ProgressEvent.parse(line: #"{"schema_version":99,"event":"progress","command":"scan","mode":"report","phase":"size","items_scanned":0,"bytes_found":0,"current_path":null,"percent":null}"#))
        XCTAssertNil(ProgressEvent.parse(line: #"{"schema_version":1,"event":"bogus_event","command":"scan","mode":"report","phase":"size","items_scanned":0,"bytes_found":0,"current_path":null,"percent":null}"#))
        XCTAssertNil(ProgressEvent.parse(line: #"{"event":"progress"}"#))
    }

    func testCleanRunStateReducer() {
        var state = CleanRunState()
        let lines = [
            #"{"schema_version":1,"event":"item_delete_started","command":"clean","mode":"apply","phase":"delete","items_scanned":4,"bytes_found":7680,"current_path":"/d","percent":0,"path":"/a/.build","category":"swift-build","bytes":4096,"verdict":"deleting"}"#,
            #"{"schema_version":1,"event":"item_deleted","command":"clean","mode":"apply","phase":"delete","items_scanned":4,"bytes_found":7680,"current_path":"/d","percent":50,"path":"/a/.build","category":"swift-build","bytes":4096,"bytes_freed":4096,"verdict":"deleted"}"#,
            #"{"schema_version":1,"event":"item_delete_failed","command":"clean","mode":"apply","phase":"delete","items_scanned":4,"bytes_found":7680,"current_path":"/d","percent":75,"path":"/b","category":"node-modules","bytes":2048,"bytes_freed":0,"verdict":"failed","reason":"permission denied"}"#,
            #"{"schema_version":1,"event":"item_skipped_unsafe","command":"clean","mode":"apply","phase":"delete","items_scanned":4,"bytes_found":7680,"current_path":"/d","percent":100,"path":"/c","category":null,"bytes":0,"bytes_freed":0,"verdict":"skipped_unsafe","reason":"unknown path"}"#,
            #"{"schema_version":1,"event":"clean_completed","command":"clean","mode":"apply","phase":"done","items_scanned":4,"bytes_found":7680,"current_path":null,"percent":100,"freed_bytes":4096}"#,
        ]
        for line in lines {
            let ev = ProgressEvent.parse(line: line)
            XCTAssertNotNil(ev, line)
            if let ev { state.apply(ev) }
        }
        XCTAssertEqual(state.startedCount, 1)
        XCTAssertEqual(state.deleted.map(\.path), ["/a/.build"])
        XCTAssertEqual(state.confirmedFreedBytes, 4096)
        XCTAssertEqual(state.failed.first?.reason, "permission denied")
        XCTAssertEqual(state.skipped.first?.path, "/c")
        XCTAssertEqual(state.skipped.first?.category, nil)
        XCTAssertEqual(state.terminalFreedBytes, 4096)
        XCTAssertEqual(state.totalResolved, 3)
    }

    func testFormatting() {
        XCTAssertEqual(ScourFormat.bytes(0), "0 B")
        XCTAssertEqual(ScourFormat.bytes(512), "512 B")
        XCTAssertEqual(ScourFormat.bytes(1024), "1 KB")
        XCTAssertEqual(ScourFormat.bytes(1536), "1.5 KB")
        XCTAssertEqual(ScourFormat.bytes(1_073_741_824), "1 GB")
        XCTAssertEqual(ScourFormat.bytes(2_500_000_000), "2.3 GB")
        XCTAssertEqual(ScourFormat.age(days: -1), "age unknown")
        XCTAssertEqual(ScourFormat.age(days: 0), "today")
        XCTAssertEqual(ScourFormat.age(days: 1), "1d ago")
        XCTAssertEqual(ScourFormat.age(days: 40), "40d ago")
        XCTAssertNotNil(scourDiskFreeBytes())
        XCTAssertGreaterThan(scourDiskFreeBytes() ?? 0, 0)
    }
}

final class PreviewSelectionTests: XCTestCase {
    private func item(_ path: String, category: String, bytes: UInt64, safe: Bool, containedBy: String? = nil) -> ScanItem {
        ScanItem(path: path, category: category, bytes: bytes, fileCount: 1, ageDays: 40,
                 safe: safe, reason: safe ? "ok" : "dirty", scope: "root",
                 containedBy: containedBy, pruneOnly: nil, selected: nil, deleted: nil)
    }

    func testStartsEmptyAndCategoryChecksSafeOnly() {
        var preview = PreviewSelection(items: [
            item("/a/.build", category: "swift-build", bytes: 4096, safe: true),
            item("/b/.build", category: "swift-build", bytes: 1024, safe: false),
            item("/c/node_modules", category: "node-modules", bytes: 2048, safe: true),
            item("/c/node_modules/.inner", category: "node-modules", bytes: 512, safe: true, containedBy: "/c/node_modules"),
        ])
        XCTAssertEqual(preview.selectedCount, 0)
        XCTAssertFalse(preview.isCategoryChecked("swift-build"))

        preview.setCategory("swift-build", checked: true)
        XCTAssertEqual(preview.selectedPaths, ["/a/.build"])
        XCTAssertTrue(preview.isCategoryChecked("swift-build"))

        // Locked items cannot be toggled on.
        preview.toggleItem(path: "/b/.build")
        XCTAssertFalse(preview.selectedPaths.contains("/b/.build"))

        preview.toggleItem(path: "/c/node_modules")
        XCTAssertTrue(preview.isSelected(path: "/c/node_modules"))
        preview.toggleItem(path: "/c/node_modules")
        XCTAssertFalse(preview.isSelected(path: "/c/node_modules"))

        preview.setCategory("node-modules", checked: true)
        XCTAssertEqual(preview.selectedCount, 3)
        // counted excludes the contained item's bytes; gross includes it.
        XCTAssertEqual(preview.countedBytes, 4096 + 2048)
        XCTAssertEqual(preview.grossBytes, 4096 + 2048 + 512)

        preview.setCategory("swift-build", checked: false)
        XCTAssertFalse(preview.selectedPaths.contains("/a/.build"))
        XCTAssertEqual(preview.sortedSelectedPaths, ["/c/node_modules", "/c/node_modules/.inner"])
    }

    func testContainedItemCountedWhenSelectedAlone() {
        // #14: selecting just the nested item (its safe ancestor stays)
        // must show the nested item's real bytes, matching the engine's
        // freed_bytes credit — not 0.
        let parent = item("/repo/clone", category: "scratch-clone", bytes: 4096, safe: true)
        let child = item("/repo/clone/.build", category: "swift-build", bytes: 512, safe: true,
                         containedBy: "/repo/clone")
        var preview = PreviewSelection(items: [parent, child])
        preview.toggleItem(path: "/repo/clone/.build")
        XCTAssertEqual(preview.selectedCount, 1)
        XCTAssertEqual(preview.countedBytes, 512)
        XCTAssertEqual(preview.grossBytes, 512)
        // Selecting the ancestor too must not double-count the child.
        preview.toggleItem(path: "/repo/clone")
        XCTAssertEqual(preview.countedBytes, 4096)
        XCTAssertEqual(preview.grossBytes, 4096 + 512)
        // An unsafe (family-blocked) contained item is locked, as the
        // engine reports it safe == false.
        let blocked = item("/repo/recent/.build", category: "swift-build", bytes: 512, safe: false,
                           containedBy: "/repo/recent")
        var locked = PreviewSelection(items: [blocked])
        locked.toggleItem(path: "/repo/recent/.build")
        XCTAssertEqual(locked.selectedCount, 0)
    }

    func testDeletedItemsNotSelectable() {
        var deleted = item("/a/.build", category: "swift-build", bytes: 1, safe: true)
        deleted.deleted = true
        var preview = PreviewSelection(items: [deleted])
        preview.setCategory("swift-build", checked: true)
        XCTAssertEqual(preview.selectedCount, 0)
        XCTAssertFalse(preview.isCategoryChecked("swift-build"))
    }
}

final class DoctorAttentionTests: XCTestCase {
    private func check(_ name: String, _ status: String, _ detail: String = "detail") -> DoctorCheck {
        DoctorCheck(name: name, status: status, detail: detail)
    }

    func testMapping() {
        let attention = scourDoctorAttention(checks: [
            check("config", "warn", "WARNING: protected list is empty"),
            check("full-disk-access", "warn", "some Library paths unreadable (shallow check)"),
            check("git", "ok"),
            check("disk-free", "ok"),
            check("simulator", "warn", "not implemented until v1.1"),
            check("category-locations", "warn", "0 of 7 present"),
        ])
        XCTAssertEqual(attention.map(\.id), ["config", "full-disk-access"])
        XCTAssertEqual(attention[0].title, "No paths are protected")
        XCTAssertTrue(attention[0].detail.contains("protected"))
        XCTAssertFalse(attention[0].showsFDASettingsButton)
        XCTAssertTrue(attention[1].showsFDASettingsButton)

        // git warn alone is not attention (fail-closed verdicts already
        // mark git-guarded items unsafe); git fail is.
        XCTAssertEqual(scourDoctorAttention(checks: [check("git", "warn")]).count, 0)
        XCTAssertEqual(scourDoctorAttention(checks: [check("git", "fail")]).map(\.id), ["git"])
        XCTAssertEqual(scourDoctorAttention(checks: [check("config", "fail", "bad toml")]).first?.title, "Scour config problem")
        XCTAssertEqual(scourDoctorAttention(checks: [check("disk-free", "warn")]).map(\.id), ["disk-free"])
        XCTAssertEqual(scourDoctorAttention(checks: [check("config", "ok"), check("full-disk-access", "ok")]).count, 0)
    }
}

final class LaunchAtLoginMappingTests: XCTestCase {
    func testStateMapping() {
        XCTAssertEqual(LaunchAtLogin.state(from: .enabled), .enabled)
        XCTAssertEqual(LaunchAtLogin.state(from: .requiresApproval), .enabled)
        XCTAssertEqual(LaunchAtLogin.state(from: .notRegistered), .disabled)
        if case .unavailable = LaunchAtLogin.state(from: .notFound) {
        } else {
            XCTFail("notFound should map to unavailable")
        }
        XCTAssertTrue(LaunchAtLogin.isChecked(.enabled))
        XCTAssertFalse(LaunchAtLogin.isChecked(.disabled))
    }
}
