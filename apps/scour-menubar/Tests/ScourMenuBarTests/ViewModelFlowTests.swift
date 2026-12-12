import Foundation
import XCTest
@testable import ScourMenuBar

@MainActor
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

    private func makeVM(override: String? = nil) -> ScourViewModel {
        ScourViewModel(
            engineOverride: override ?? stub.url.path,
            supportDir: supportDir,
            notifier: notifier,
            searchDirs: [],
            bundledCandidates: [])
    }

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
}
