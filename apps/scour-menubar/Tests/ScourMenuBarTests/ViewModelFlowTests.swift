import Foundation
import XCTest
@testable import ScourMenuBar

final class ViewModelFlowTests: XCTestCase {
    private var dir: URL!
    private var supportDir: URL!
    private var stub: StubEngine!
    private var notifier: FakeNotifier!

    override func setUp() async throws {
        try await super.setUp()
        dir = try StubEngine.makeTempDir(testName: "vmflow")
        supportDir = dir.appendingPathComponent("support", isDirectory: true)
        stub = try StubEngine.make(in: dir)
        notifier = FakeNotifier()
    }

    override func tearDown() async throws {
        if let dir { try? FileManager.default.removeItem(at: dir) }
        try await super.tearDown()
    }

    @MainActor
    private func makeVM(override: String? = nil) -> ScourViewModel {
        ScourViewModel(
            engineOverride: override ?? stub.url.path,
            supportDir: supportDir,
            notifier: notifier,
            searchDirs: [],
            bundledCandidates: [])
    }

    @MainActor
    func testBootstrapReadyAndDoctorAttention() async {
        let vm = makeVM()
        await vm.bootstrap()
        XCTAssertEqual(vm.engineStatus, .ready(path: stub.url.path))
        XCTAssertTrue(vm.canScan)
        // Stub doctor warns config (empty protected) + FDA; simulator
        // is not an attention item.
        XCTAssertEqual(vm.attention.map(\.id), ["config", "full-disk-access"])
        XCTAssertEqual(vm.statusTitle, "Attention")
        XCTAssertEqual(vm.statusIconName, "exclamationmark.triangle.fill")
        XCTAssertNotNil(vm.diskFreeBytes)
    }

    @MainActor
    func testMissingEngineDisablesEverything() async {
        let vm = makeVM(override: "/nonexistent/scour-xyz")
        await vm.bootstrap()
        XCTAssertEqual(vm.engineStatus, .missing)
        XCTAssertFalse(vm.canScan)
        XCTAssertFalse(vm.canClean)
        await vm.runScan()
        XCTAssertNil(vm.scanResult)
        XCTAssertTrue(vm.statusTitle.contains("no engine"))
    }

    @MainActor
    func testWrongSchemaEngineIsIncompatible() async throws {
        let badDir = try StubEngine.makeTempDir(testName: "vm-schema")
        defer { try? FileManager.default.removeItem(at: badDir) }
        let badStub = try StubEngine.make(in: badDir, schema: 99)
        let vm = ScourViewModel(engineOverride: badStub.url.path, supportDir: supportDir,
                                notifier: notifier, searchDirs: [], bundledCandidates: [])
        await vm.bootstrap()
        guard case .incompatible = vm.engineStatus else {
            return XCTFail("expected incompatible, got \(vm.engineStatus)")
        }
        XCTAssertFalse(vm.canScan)
        await vm.runScan()
        XCTAssertNil(vm.scanResult)
    }

    @MainActor
    func testFullCleanFlowPreviewConfirmApplyAudit() async throws {
        let vm = makeVM()
        await vm.bootstrap()
        await vm.runScan()
        XCTAssertEqual(vm.scanResult?.items.count, 4)
        XCTAssertEqual(vm.scanResult?.summary.reclaimableBytes, 6144)
        // Last-scan persisted for the status item after relaunch.
        let persisted = LastScanStore(paths: AppPaths(supportDir: supportDir)).load()
        XCTAssertEqual(persisted?.reclaimableBytes, 6144)

        // Preview: engine dry-run happened, selection starts empty.
        await vm.startPreview()
        XCTAssertTrue(vm.showPreview)
        XCTAssertEqual(vm.preview?.selectedCount, 0)
        XCTAssertEqual(vm.previewRefusedCount, 0)
        XCTAssertFalse(stub.sawApply(), "preview must never call --apply")

        // Category check selects safe items only (locked dirtied item
        // in the same category cannot be toggled).
        vm.previewSetCategory("swift-build", checked: true)
        XCTAssertEqual(vm.preview?.selectedPaths, ["/Users/test/Developer/clean-swift/.build"])
        vm.previewToggleItem(path: "/Users/test/Developer/dirty-swift/.build")
        XCTAssertEqual(vm.preview?.selectedCount, 1)

        // Confirm: engine re-dry-runs the exact selection.
        await vm.confirmSelection()
        XCTAssertTrue(vm.showConfirm)
        XCTAssertEqual(vm.confirmModel?.items.map(\.path), ["/Users/test/Developer/clean-swift/.build"])
        XCTAssertEqual(vm.confirmModel?.countedBytes, 4096)
        XCTAssertFalse(stub.sawApply(), "confirm sheet must not call --apply yet")

        // Cancel at confirm deletes nothing.
        vm.cancelConfirm()
        XCTAssertFalse(vm.showConfirm)
        XCTAssertFalse(stub.sawApply())

        // Re-confirm and apply: exactly one --apply, one notification,
        // audit entry matching the engine result.
        await vm.confirmSelection()
        await vm.confirmClean()
        XCTAssertTrue(stub.sawApply())
        XCTAssertEqual(stub.applyCount(), 1)
        XCTAssertEqual(vm.completion?.freedBytes, 4096)
        XCTAssertEqual(vm.completion?.deleted.map(\.path), ["/Users/test/Developer/clean-swift/.build"])
        XCTAssertEqual(vm.completion?.partial, false)
        XCTAssertEqual(notifier.notifications, [4096])
        XCTAssertEqual(vm.auditEntries.count, 1)
        XCTAssertEqual(vm.auditEntries.first?.freedBytes, 4096)
        XCTAssertEqual(vm.auditEntries.first?.deleted.first?.path, "/Users/test/Developer/clean-swift/.build")
        XCTAssertNil(vm.scanResult, "scan result must be cleared as stale after apply")
        XCTAssertFalse(vm.showPreview)
        XCTAssertFalse(vm.showConfirm)
    }

    @MainActor
    func testCancelPreviewNeverApplies() async {
        let vm = makeVM()
        await vm.bootstrap()
        await vm.runScan()
        await vm.startPreview()
        XCTAssertTrue(vm.showPreview)
        vm.previewSetCategory("node-modules", checked: true)
        XCTAssertEqual(vm.preview?.selectedCount, 1)
        vm.cancelPreview()
        XCTAssertFalse(vm.showPreview)
        XCTAssertNil(vm.preview)
        XCTAssertFalse(stub.sawApply(), "cancelling preview must never reach --apply")
        XCTAssertTrue(notifier.notifications.isEmpty)
        XCTAssertTrue(vm.auditEntries.isEmpty)
    }

    @MainActor
    func testPreviewSelectionFileSentPathsOnly() async {
        let vm = makeVM()
        await vm.bootstrap()
        await vm.runScan()
        await vm.startPreview()
        vm.previewSetCategory("node-modules", checked: true)
        await vm.confirmSelection()
        // Last stub invocation: clean dry-run whose selection file
        // contained exactly the node_modules path.
        let entries = stub.logEntries()
        let cleanDryRuns = entries.filter { ($0["argv"] as? [String])?.contains("clean") == true && !($0["argv"] as? [String] ?? []).contains("--apply") }
        XCTAssertFalse(cleanDryRuns.isEmpty)
        let sel = cleanDryRuns.last?["selection"] as? [String: Any]
        XCTAssertEqual(sel?["paths"] as? [String], ["/Users/test/Developer/node-app/node_modules"])
        XCTAssertEqual(vm.confirmModel?.countedBytes, 2048)
    }

    private func scanArgvs(_ stub: StubEngine) -> [[String]] {
        stub.logEntries().compactMap { entry in
            guard let argv = entry["argv"] as? [String], argv.first == "scan" else { return nil }
            return argv
        }
    }

    private func cleanArgvs(_ stub: StubEngine, apply: Bool) -> [[String]] {
        stub.logEntries().compactMap { entry in
            guard let argv = entry["argv"] as? [String], argv.first == "clean" else { return nil }
            let isApply = argv.contains("--apply")
            return isApply == apply ? argv : nil
        }
    }

    private func flagValue(_ argv: [String], _ flag: String) -> String? {
        guard let idx = argv.firstIndex(of: flag), idx + 1 < argv.count else { return nil }
        return argv[idx + 1]
    }

    @MainActor
    func testOptInAndTrashFlagsFlowToScanPreviewConfirmApply() async {
        let vm = makeVM()
        await vm.bootstrap()
        // Defaults: everything off, Trash definitely off.
        XCTAssertFalse(vm.scanPreferences.includeGlobalCaches)
        XCTAssertFalse(vm.scanPreferences.trashEnabled)
        XCTAssertTrue(vm.scanPreferences.enabledOptInCategories.isEmpty)

        vm.setIncludeGlobalCaches(true)
        vm.setOptInCategory("simulator", enabled: true)
        vm.setOptInCategory("gradle-cache", enabled: true)
        vm.setTrashEnabled(true)
        vm.setTrashAgeText("14")
        XCTAssertTrue(vm.canScan)
        XCTAssertNil(vm.scanValidationError)

        await vm.runScan()
        XCTAssertEqual(vm.scanResult?.items.count, 4)
        let scans = scanArgvs(stub)
        XCTAssertEqual(scans.count, 1)
        let scanArgv = scans[0]
        XCTAssertTrue(scanArgv.contains("--include-global-caches"))
        XCTAssertEqual(flagValue(scanArgv, "--older-than"), "14")
        let expectedCategories = CategoryCatalog.defaultCategoryIDs + [
            "simulator", "gradle-cache", "trash",
        ]
        XCTAssertEqual(flagValue(scanArgv, "--category"), expectedCategories.joined(separator: ","))

        await vm.startPreview()
        vm.previewSetCategory("swift-build", checked: true)
        await vm.confirmSelection()
        await vm.confirmClean()

        let dryRuns = cleanArgvs(stub, apply: false)
        XCTAssertEqual(dryRuns.count, 2, "preview + selection re-check are both dry runs")
        for argv in dryRuns {
            XCTAssertTrue(argv.contains("--include-global-caches"))
            XCTAssertEqual(flagValue(argv, "--older-than"), "14")
            XCTAssertEqual(flagValue(argv, "--category"), expectedCategories.joined(separator: ","))
        }
        let applyRuns = cleanArgvs(stub, apply: true)
        XCTAssertEqual(applyRuns.count, 1)
        XCTAssertTrue(applyRuns[0].contains("--include-global-caches"))
        XCTAssertEqual(flagValue(applyRuns[0], "--older-than"), "14")
        XCTAssertEqual(flagValue(applyRuns[0], "--category"), expectedCategories.joined(separator: ","))
        XCTAssertEqual(vm.completion?.deleted.map(\.path), ["/Users/test/Developer/clean-swift/.build"])
    }

    @MainActor
    func testTrashDefaultOffAndMissingOrZeroAgeBlocksScan() async {
        let vm = makeVM()
        await vm.bootstrap()
        XCTAssertFalse(vm.scanPreferences.trashEnabled, "Trash must stay default-off")
        XCTAssertTrue(vm.canScan)

        vm.setTrashEnabled(true)
        XCTAssertFalse(vm.canScan)
        XCTAssertNotNil(vm.scanValidationError)
        await vm.runScan()
        XCTAssertNil(vm.scanResult)
        XCTAssertTrue(scanArgvs(stub).isEmpty, "blocked Trash scan must not launch the engine")

        vm.setTrashAgeText("0")
        XCTAssertFalse(vm.canScan)
        await vm.runScan()
        XCTAssertTrue(scanArgvs(stub).isEmpty)
        XCTAssertTrue(vm.errorMessage?.contains("Trash") == true)

        vm.setTrashAgeText("30")
        XCTAssertNil(vm.scanValidationError)
        XCTAssertTrue(vm.canScan)
        await vm.runScan()
        XCTAssertEqual(vm.scanResult?.items.count, 4)
        let scanArgv = scanArgvs(stub).last!
        XCTAssertEqual(flagValue(scanArgv, "--older-than"), "30")
        let cats = flagValue(scanArgv, "--category")?.split(separator: ",").map(String.init) ?? []
        XCTAssertTrue(cats.contains("trash"))
        XCTAssertFalse(scanArgv.contains("--include-global-caches"),
                       "enabling Trash must not silently enable global scope")
    }

    @MainActor
    func testReportOnlyCategoriesNeverSelectableOrSentToApply() async throws {
        let root = try StubEngine.makeTempDir(testName: "vm-report-only")
        defer { try? FileManager.default.removeItem(at: root) }
        let items = """
        [
          {"path": "/Users/test/Developer/clean-swift/.build", "category": "swift-build", "bytes": 4096, "file_count": 10, "age_days": 40, "safe": true, "reason": "SwiftPM build directory", "scope": "root"},
          {"path": "/Users/test/Library/Application Support/MobileSync/Backup/dev1", "category": "ios-backup", "bytes": 8192, "file_count": 20, "age_days": 45, "safe": true, "reason": "report-only decoy that must never become selectable", "scope": "global", "report_only": true},
          {"path": "/TimeMachineSnapshots/com.apple.TimeMachine.2026-01-01-000000.local", "category": "time-machine-snapshot", "bytes": 2048, "file_count": 0, "age_days": 45, "safe": true, "reason": "report-only decoy that must never become selectable", "scope": "global", "report_only": true}
        ]
        """
        let customStub = try StubEngine.make(in: root, itemsJSON: items)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let vm = ScourViewModel(engineOverride: customStub.url.path, supportDir: support,
                                notifier: notifier, searchDirs: [], bundledCandidates: [])
        await vm.bootstrap()
        await vm.runScan()
        XCTAssertEqual(vm.scanResult?.items.count, 3)

        await vm.startPreview()
        XCTAssertTrue(vm.showPreview)
        XCTAssertEqual(vm.preview?.selectedCount, 0)
        let backupPath = "/Users/test/Library/Application Support/MobileSync/Backup/dev1"
        let snapshotPath = "/TimeMachineSnapshots/com.apple.TimeMachine.2026-01-01-000000.local"
        vm.previewSetCategory("ios-backup", checked: true)
        vm.previewSetCategory("time-machine-snapshot", checked: true)
        vm.previewToggleItem(path: backupPath)
        vm.previewToggleItem(path: snapshotPath)
        XCTAssertEqual(vm.preview?.selectedCount, 0)

        vm.previewSetCategory("swift-build", checked: true)
        XCTAssertEqual(vm.preview?.selectedPaths, ["/Users/test/Developer/clean-swift/.build"])
        await vm.confirmSelection()
        XCTAssertEqual(vm.confirmModel?.items.map(\.path), ["/Users/test/Developer/clean-swift/.build"])
        await vm.confirmClean()
        XCTAssertEqual(customStub.applyCount(), 1)
        XCTAssertEqual(vm.completion?.deleted.map(\.path), ["/Users/test/Developer/clean-swift/.build"])
        XCTAssertFalse(vm.completion?.deleted.contains { $0.path == backupPath || $0.path == snapshotPath } ?? true)
        for entry in customStub.logEntries() {
            guard let argv = entry["argv"] as? [String], argv.first == "clean" else { continue }
            let sel = entry["selection"] as? [String: Any]
            let paths = sel?["paths"] as? [String] ?? []
            XCTAssertFalse(paths.contains(backupPath), "report-only backup path must never be sent")
            XCTAssertFalse(paths.contains(snapshotPath), "report-only snapshot path must never be sent")
        }
    }

    @MainActor
    func testConfirmNamesContainedItemsDeletedWithSelectedParent() async throws {
        // Real engine behaviour (found by RealEngineIntegrationTests):
        // a dry-run marks only the selected parent `selected`, but
        // --apply also deletes items contained in it. The confirm
        // sheet must name them, with bytes counted once.
        let root = try StubEngine.makeTempDir(testName: "vm-contained")
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = "/Users/test/Developer/t3-runs/scratch-old"
        let child = parent + "/.build"
        let items = """
        [
          {"path": "\(parent)", "category": "scratch-clone", "bytes": 8192, "file_count": 20, "age_days": 40, "safe": true, "reason": "clean scratch clone past age threshold", "scope": "root"},
          {"path": "\(child)", "category": "swift-build", "bytes": 4096, "file_count": 10, "age_days": 40, "safe": true, "reason": "SwiftPM build directory", "scope": "root", "contained_by": "\(parent)"},
          {"path": "/Users/test/Developer/node-app/node_modules", "category": "node-modules", "bytes": 2048, "file_count": 5, "age_days": 40, "safe": true, "reason": "node_modules directory", "scope": "root"}
        ]
        """
        let customStub = try StubEngine.make(in: root, itemsJSON: items)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let vm = ScourViewModel(engineOverride: customStub.url.path, supportDir: support,
                                notifier: notifier, searchDirs: [], bundledCandidates: [])
        await vm.bootstrap()
        await vm.runScan()
        await vm.startPreview()
        vm.previewToggleItem(path: parent)
        XCTAssertEqual(vm.preview?.selectedPaths, [parent])
        await vm.confirmSelection()
        XCTAssertEqual(vm.confirmModel?.items.map(\.path).sorted(), [child, parent].sorted())
        XCTAssertEqual(vm.confirmModel?.countedBytes, 8192, "contained bytes count through the parent, once")
        XCTAssertEqual(vm.confirmModel?.grossBytes, 12288)
    }
}
