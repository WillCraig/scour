import Foundation
import XCTest
@testable import ScourMenuBar

/// End-to-end tests against the REAL built `scour` engine (not the
/// stub), driving the same `ScourViewModel` calls the panel buttons
/// make: bootstrap/doctor -> scan (--progress) -> preview dry-run ->
/// selection -> confirm dry-run -> apply -> audit + one notification.
///
/// Gated and skipped unless BOTH variables are set:
///   SCOUR_REAL_ENGINE_PATH  absolute path to a built `scour` binary
///   SCOUR_FIXTURE_HOME      throwaway fake $HOME (e.g. bench/generate-fixtures output `home/`)
/// and the test process itself runs with HOME == SCOUR_FIXTURE_HOME,
/// with the fixture config at `$HOME/.config/scour/config.toml`, so
/// the engine can only ever see (and apply to) fixture paths.
///
/// Example:
///   python3 bench/generate-fixtures --output /tmp/scour-fixtures --scale small
///   mkdir -p /tmp/scour-fixtures/home/.config/scour
///   cp /tmp/scour-fixtures/config.toml /tmp/scour-fixtures/home/.config/scour/config.toml
///   HOME=/tmp/scour-fixtures/home \
///   SCOUR_REAL_ENGINE_PATH=$PWD/apps/scour-menubar/.build/ScourMenuBar.app/Contents/Helpers/scour \
///   SCOUR_FIXTURE_HOME=/tmp/scour-fixtures/home \
///   swift test --package-path apps/scour-menubar --filter RealEngineIntegrationTests
final class RealEngineIntegrationTests: XCTestCase {
    private var enginePath: String!
    private var fixtureHome: String!
    private var supportDir: URL!
    private var notifier: FakeNotifier!
    private var defaults: UserDefaults!
    private var defaultsSuite: String!

    override func setUp() async throws {
        try await super.setUp()
        let env = ProcessInfo.processInfo.environment
        guard let engine = env["SCOUR_REAL_ENGINE_PATH"], !engine.isEmpty,
              let home = env["SCOUR_FIXTURE_HOME"], !home.isEmpty else {
            throw XCTSkip("Set SCOUR_REAL_ENGINE_PATH and SCOUR_FIXTURE_HOME to run real-engine integration tests.")
        }
        // Safety gate: never let --apply run unless the engine will
        // resolve ~ and its default config inside the fixture home.
        guard env["HOME"] == home else {
            throw XCTSkip("Refusing to run: HOME (\(env["HOME"] ?? "unset")) != SCOUR_FIXTURE_HOME (\(home)).")
        }
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: engine), "engine not executable: \(engine)")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: home + "/.config/scour/config.toml"),
            "fixture config missing at $HOME/.config/scour/config.toml")
        enginePath = engine
        fixtureHome = home
        supportDir = try StubEngine.makeTempDir(testName: "real-engine")
            .appendingPathComponent("support", isDirectory: true)
        notifier = FakeNotifier()
        defaultsSuite = "scour-menubar-real-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuite)
    }

    override func tearDown() async throws {
        if let defaultsSuite { UserDefaults.standard.removeSuite(named: defaultsSuite) }
        if let supportDir { try? FileManager.default.removeItem(at: supportDir.deletingLastPathComponent()) }
        try await super.tearDown()
    }

    @MainActor
    private func makeVM(engineOverride: String? = nil,
                        searchDirs: [String] = [],
                        bundledCandidates: [String] = []) -> ScourViewModel {
        ScourViewModel(
            engineOverride: engineOverride ?? enginePath,
            supportDir: supportDir,
            notifier: notifier,
            defaults: defaults,
            searchDirs: searchDirs,
            bundledCandidates: bundledCandidates)
    }

    func testRealEngineDiscoveryFallbackOrder() throws {
        let dir = try StubEngine.makeTempDir(testName: "real-locate")
        defer { try? FileManager.default.removeItem(at: dir) }
        let link = dir.appendingPathComponent("scour")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: enginePath))

        // Override beats bundled beats search dirs.
        XCTAssertEqual(
            EngineLocator.locate(overridePath: enginePath, bundledCandidates: [link.path], searchDirs: [dir.path]),
            enginePath)
        XCTAssertEqual(
            EngineLocator.locate(overridePath: "/nonexistent/scour", bundledCandidates: [link.path], searchDirs: ["/nonexistent-dir"]),
            link.path)
        XCTAssertEqual(
            EngineLocator.locate(overridePath: nil, bundledCandidates: [], searchDirs: [dir.path]),
            link.path)
        XCTAssertNil(
            EngineLocator.locate(overridePath: nil, bundledCandidates: [], searchDirs: []))
    }

    @MainActor
    func testRealEngineBundledFallbackBootstraps() async {
        // No override: the bundled-helper candidate must be found and
        // pass the real compatibility gate (version + v1.2 caps + doctor).
        let vm = ScourViewModel(
            engineOverride: nil,
            supportDir: supportDir,
            notifier: notifier,
            defaults: defaults,
            searchDirs: [],
            bundledCandidates: [enginePath])
        await vm.bootstrap()
        XCTAssertEqual(vm.engineStatus, .ready(path: enginePath))
        XCTAssertNotNil(vm.doctor, "bootstrap must run the real doctor")
    }

    @MainActor
    func testRealEngineFullFlowScanPreviewConfirmApplyAudit() async throws {
        let vm = makeVM()
        await vm.bootstrap()
        guard case .ready = vm.engineStatus else {
            return XCTFail("real engine must pass the gate, got \(vm.engineStatus)")
        }
        XCTAssertNotNil(vm.doctor)
        XCTAssertTrue(vm.canScan)

        await vm.runScan()
        let scan = try XCTUnwrap(vm.scanResult, "real scan must produce a result (error: \(vm.errorMessage ?? "none"))")
        // Every path the engine reports must stay inside the fixture home.
        for item in scan.items {
            XCTAssertTrue(item.path.hasPrefix(fixtureHome), "scan escaped fixture home: \(item.path)")
        }
        XCTAssertFalse(scan.items.isEmpty)
        XCTAssertNotNil(vm.progress, "--progress events must have streamed into the view model")
        let persisted = LastScanStore(paths: AppPaths(supportDir: supportDir)).load()
        XCTAssertEqual(persisted?.reclaimableBytes, scan.summary.reclaimableBytes)

        let unsafe = try XCTUnwrap(scan.items.first { !$0.safe }, "fixtures must include unsafe items")
        XCTAssertTrue(vm.canClean)

        // Preview: fresh engine dry-run; nothing selected by default;
        // unsafe items are visible but locked (toggling is a no-op).
        await vm.startPreview()
        XCTAssertTrue(vm.showPreview, "preview sheet state (error: \(vm.sheetErrorMessage ?? "none"))")
        let preview = try XCTUnwrap(vm.preview)
        XCTAssertEqual(preview.selectedCount, 0)
        XCTAssertTrue(preview.items.contains { $0.path == unsafe.path }, "unsafe item must stay visible in preview")
        XCTAssertFalse(PreviewSelection.isSelectable(try XCTUnwrap(preview.items.first { $0.path == unsafe.path })))
        vm.previewToggleItem(path: unsafe.path)
        XCTAssertEqual(vm.preview?.selectedCount, 0, "locked unsafe item must not become selected")

        // Select exactly one safe, non-contained, non-empty item.
        let candidate = try XCTUnwrap(
            preview.items
                .filter { PreviewSelection.isSelectable($0) && $0.containedBy == nil && $0.bytes > 0 }
                .min(by: { $0.bytes < $1.bytes }),
            "fixtures must include a safe non-contained item with bytes")
        let bystander = try XCTUnwrap(
            preview.items.first { PreviewSelection.isSelectable($0) && $0.containedBy == nil && $0.path != candidate.path })
        vm.previewToggleItem(path: candidate.path)
        XCTAssertEqual(vm.preview?.selectedPaths, [candidate.path])

        // Confirm: engine dry-runs the exact selection and names it
        // with its counted byte total; nothing is deleted yet. Items
        // contained in the selected parent are named too (the engine
        // deletes them with the parent), but their bytes count once.
        let expectedDeleted = ([candidate.path]
            + preview.items.filter { $0.containedBy == candidate.path && $0.safe }.map(\.path)).sorted()
        await vm.confirmSelection()
        XCTAssertTrue(vm.showConfirm, "confirm sheet state (error: \(vm.sheetErrorMessage ?? "none"))")
        let confirm = try XCTUnwrap(vm.confirmModel)
        XCTAssertEqual(confirm.items.map(\.path).sorted(), expectedDeleted)
        XCTAssertEqual(confirm.countedBytes, candidate.bytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: candidate.path), "confirm must not delete")

        // Apply: exactly the confirmed item goes, the audit entry is
        // written and reloadable (what the audit history renders), and
        // exactly one completion notification fires.
        await vm.confirmClean()
        let completion = try XCTUnwrap(vm.completion, "apply must complete (error: \(vm.errorMessage ?? "none"))")
        XCTAssertFalse(completion.partial)
        XCTAssertEqual(completion.deleted.map(\.path).sorted(), expectedDeleted,
                       "apply must delete exactly what confirm named (incl. contained items)")
        XCTAssertGreaterThan(completion.freedBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: candidate.path), "applied item must be deleted")
        XCTAssertTrue(FileManager.default.fileExists(atPath: bystander.path), "unselected item must survive")
        XCTAssertTrue(FileManager.default.fileExists(atPath: unsafe.path), "unsafe item must survive")

        XCTAssertEqual(notifier.notifications, [completion.freedBytes], "exactly one notification per clean")
        XCTAssertEqual(vm.auditEntries.count, 1)
        let reloaded = AuditStore(paths: AppPaths(supportDir: supportDir)).loadEntries()
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded.first?.id, vm.auditEntries.first?.id)
        XCTAssertEqual(reloaded.first?.freedBytes, completion.freedBytes)
        XCTAssertEqual(reloaded.first?.deleted.map(\.path).sorted(), expectedDeleted)
        XCTAssertNil(vm.scanResult, "scan result must be cleared as stale after apply")
    }
}
