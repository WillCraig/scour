import Foundation
import XCTest
@testable import ScourMenuBar

final class CategoryCatalogTests: XCTestCase {
    func testCatalogCoversEveryMergedCategoryIdWithLabels() {
        let ids = CategoryCatalog.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "category ids must be unique")
        XCTAssertEqual(CategoryCatalog.defaultCategoryIDs, [
            "derived-data", "xcresult", "swift-build", "rust-target", "node-modules", "next-build",
            "git-worktree", "scratch-clone", "homebrew-cache", "cargo-cache", "npm-cache", "pnpm-store",
            "python-cache", "ios-backup", "time-machine-snapshot", "browser-cache", "installer",
        ])
        XCTAssertEqual(CategoryCatalog.v11OptInCategoryIDs, [
            "simulator", "xctest-device", "device-support", "gradle-cache",
            "maven-cache", "bun-cache", "library-caches", "library-logs",
        ])
        XCTAssertEqual(CategoryCatalog.reportOnlyCategoryIDs, ["ios-backup", "time-machine-snapshot"])

        let expected: Set<String> = Set(CategoryCatalog.defaultCategoryIDs)
            .union(CategoryCatalog.v11OptInCategoryIDs)
            .union(["trash", "orphan-leftover"])
        XCTAssertEqual(Set(ids), expected)
        XCTAssertEqual(CategoryCatalog.explicitOptInCategoryIDs,
                       CategoryCatalog.v11OptInCategoryIDs + ["orphan-leftover"])
        for id in expected {
            let d = CategoryCatalog.descriptor(for: id)
            XCTAssertNotNil(d, "missing descriptor for \(id)")
            XCTAssertFalse((d?.label ?? "").isEmpty, "empty label for \(id)")
            XCTAssertFalse((d?.detail ?? "").isEmpty, "empty detail for \(id)")
        }
        XCTAssertEqual(CategoryCatalog.label(for: "simulator"), "Simulators (Shutdown only)")
        XCTAssertEqual(CategoryCatalog.label(for: "unknown-id"), "unknown-id")
    }

    func testOptInAndReportOnlyStatesMirrorCLI() {
        for id in CategoryCatalog.defaultCategoryIDs {
            let d = CategoryCatalog.descriptor(for: id)!
            XCTAssertTrue(d.isDefaultCategory, id)
            XCTAssertFalse(d.requiresExplicitCategory, id)
        }
        for id in CategoryCatalog.v11OptInCategoryIDs {
            let d = CategoryCatalog.descriptor(for: id)!
            XCTAssertFalse(d.isDefaultCategory, id)
            XCTAssertTrue(d.requiresExplicitCategory, "\(id) needs explicit --category")
            XCTAssertTrue(d.requiresGlobalCachesOptIn, "\(id) needs global opt-in")
            XCTAssertTrue(d.isGlobalScope, id)
            XCTAssertFalse(d.isReportOnly, id)
            XCTAssertFalse(d.requiresExplicitAgeRule, id)
        }
        let orphan = CategoryCatalog.descriptor(for: "orphan-leftover")!
        XCTAssertFalse(orphan.isDefaultCategory)
        XCTAssertTrue(orphan.isGlobalScope)
        XCTAssertTrue(orphan.requiresExplicitCategory)
        XCTAssertTrue(orphan.requiresGlobalCachesOptIn)
        XCTAssertFalse(orphan.requiresExplicitAgeRule)
        XCTAssertFalse(orphan.isReportOnly)
        XCTAssertTrue(orphan.label.lowercased().contains("not an uninstaller"))
        for id in ["browser-cache", "installer"] {
            let d = CategoryCatalog.descriptor(for: id)!
            XCTAssertTrue(d.isDefaultCategory, id)
            XCTAssertTrue(d.isGlobalScope, id)
            XCTAssertTrue(d.requiresGlobalCachesOptIn, id)
            XCTAssertFalse(d.requiresExplicitCategory, id)
            XCTAssertFalse(d.isReportOnly, id)
        }
        let trash = CategoryCatalog.descriptor(for: "trash")!
        XCTAssertFalse(trash.isDefaultCategory)
        XCTAssertTrue(trash.isGlobalScope)
        XCTAssertTrue(trash.requiresExplicitCategory)
        XCTAssertTrue(trash.requiresGlobalCachesOptIn)
        XCTAssertTrue(trash.requiresExplicitAgeRule)
        XCTAssertNil(trash.defaultAgeDays)
        XCTAssertFalse(trash.isReportOnly)

        for id in CategoryCatalog.reportOnlyCategoryIDs {
            let d = CategoryCatalog.descriptor(for: id)!
            XCTAssertTrue(d.isReportOnly, id)
            XCTAssertTrue(CategoryCatalog.isReportOnly(id), id)
            XCTAssertTrue(d.isDefaultCategory, id)
        }
        XCTAssertFalse(CategoryCatalog.isReportOnly("installer"))
        XCTAssertEqual(CategoryCatalog.descriptors(in: .reportOnly).map(\.id),
                       CategoryCatalog.reportOnlyCategoryIDs)
        XCTAssertEqual(CategoryCatalog.v11OptInDescriptors.map(\.id),
                       CategoryCatalog.v11OptInCategoryIDs)
    }
}

final class ScanPreferencesTests: XCTestCase {
    func testDefaultsAreAllOptOffWithTrashDefaultOff() {
        let p = ScanPreferences()
        XCTAssertFalse(p.includeGlobalCaches)
        XCTAssertTrue(p.enabledOptInCategories.isEmpty)
        XCTAssertFalse(p.trashEnabled, "Trash must never be default-on in the UI")
        XCTAssertNil(p.trashAgeDays)
        XCTAssertNil(p.validationError)
        XCTAssertFalse(p.usesExplicitCategoryList)
        XCTAssertEqual(p.engineOptions, EngineScanOptions())
        XCTAssertEqual(p.engineOptions.arguments, [])
        XCTAssertFalse(p.enabledCategoryIDs.contains("trash"))
        XCTAssertFalse(p.enabledCategoryIDs.contains("simulator"))
        XCTAssertEqual(p.enabledCategoryIDs, CategoryCatalog.defaultCategoryIDs)
        for id in CategoryCatalog.v11OptInCategoryIDs {
            XCTAssertFalse(p.discoveryRequirementMet(for: id), id)
        }
        XCTAssertFalse(p.discoveryRequirementMet(for: "trash"))
        XCTAssertFalse(p.discoveryRequirementMet(for: "browser-cache"))
        XCTAssertFalse(p.discoveryRequirementMet(for: "installer"))
        XCTAssertFalse(p.discoveryRequirementMet(for: "ios-backup"))
        XCTAssertFalse(p.discoveryRequirementMet(for: "orphan-leftover"))
    }

    func testOrphanLeftoverIsExplicitDoubleOptInNotDefault() {
        var p = ScanPreferences()
        p.enabledOptInCategories = ["orphan-leftover"]
        XCTAssertTrue(p.usesExplicitCategoryList)
        XCTAssertEqual(p.engineOptions.categories,
                       CategoryCatalog.defaultCategoryIDs + ["orphan-leftover"])
        XCTAssertFalse(p.engineOptions.includeGlobalCaches)
        XCTAssertFalse(p.discoveryRequirementMet(for: "orphan-leftover"))
        p.includeGlobalCaches = true
        XCTAssertTrue(p.discoveryRequirementMet(for: "orphan-leftover"))
        XCTAssertTrue(p.engineOptions.arguments.contains("--include-global-caches"))
    }

    func testV11CategoriesAreDoubleOptIn() {
        var p = ScanPreferences()
        p.enabledOptInCategories = ["gradle-cache", "simulator"]
        XCTAssertTrue(p.usesExplicitCategoryList)
        XCTAssertEqual(p.engineOptions.categories,
                       CategoryCatalog.defaultCategoryIDs + ["simulator", "gradle-cache"])
        XCTAssertFalse(p.engineOptions.includeGlobalCaches, "category alone never implies global scope")
        XCTAssertNil(p.engineOptions.olderThanDays)
        XCTAssertFalse(p.engineOptions.arguments.contains("--include-global-caches"))
        XCTAssertFalse(p.discoveryRequirementMet(for: "simulator"))
        XCTAssertTrue(p.discoveryRequirementMet(for: "gradle-cache") == false)

        p.includeGlobalCaches = true
        XCTAssertTrue(p.engineOptions.includeGlobalCaches)
        XCTAssertTrue(p.engineOptions.arguments.contains("--include-global-caches"))
        XCTAssertTrue(p.discoveryRequirementMet(for: "simulator"))
        XCTAssertTrue(p.discoveryRequirementMet(for: "gradle-cache"))
        XCTAssertFalse(p.discoveryRequirementMet(for: "maven-cache"))
        // Default browser/installer/report-only categories now meet global scope.
        XCTAssertTrue(p.discoveryRequirementMet(for: "browser-cache"))
        XCTAssertTrue(p.discoveryRequirementMet(for: "installer"))
        XCTAssertTrue(p.discoveryRequirementMet(for: "ios-backup"))
        XCTAssertTrue(p.discoveryRequirementMet(for: "time-machine-snapshot"))
    }

    func testTrashRequiresExplicitPositiveAgeRuleAndIsNeverDefault() {
        var p = ScanPreferences()
        p.trashEnabled = true
        XCTAssertNotNil(p.validationError, "enabling Trash without an age rule must block scanning")
        XCTAssertNil(p.engineOptions.olderThanDays)
        XCTAssertFalse(p.enabledCategoryIDs.contains("trash"))
        XCTAssertFalse(p.discoveryRequirementMet(for: "trash"))

        p.trashAgeDays = 0
        XCTAssertNotNil(p.validationError, "0 must not pass the Trash age rule")
        p.trashAgeDays = -3
        XCTAssertNotNil(p.validationError, "negative must not pass the Trash age rule")

        p.trashAgeDays = 14
        XCTAssertNil(p.validationError)
        XCTAssertEqual(p.engineOptions.olderThanDays, 14)
        XCTAssertEqual(p.enabledCategoryIDs, CategoryCatalog.defaultCategoryIDs + ["trash"])
        XCTAssertEqual(p.engineOptions.categories, CategoryCatalog.defaultCategoryIDs + ["trash"])
        let args = p.engineOptions.arguments
        XCTAssertEqual(args[0], "--category")
        let categoryArg = args[1].split(separator: ",").map(String.init)
        XCTAssertTrue(categoryArg.contains("trash"))
        XCTAssertEqual(args[args.firstIndex(of: "--older-than")! + 1], "14")
        XCTAssertFalse(args.contains("--include-global-caches"))
        // Explicit category + age rule still doesn't imply global scope; all three are separate CLI gates.
        XCTAssertTrue(p.discoveryRequirementMet(for: "trash") == false)
        p.includeGlobalCaches = true
        XCTAssertTrue(p.discoveryRequirementMet(for: "trash"))

        p.trashEnabled = false
        XCTAssertNil(p.validationError)
        XCTAssertNil(p.engineOptions.olderThanDays)
        XCTAssertFalse(p.enabledCategoryIDs.contains("trash"))
        XCTAssertFalse(p.engineOptions.arguments.contains("--older-than"))
    }

    func testUnknownOptInIdsAreIgnoredAndEngineArgumentsAreStable() {
        var p = ScanPreferences()
        p.enabledOptInCategories = ["not-a-category", "simulator"]
        p.includeGlobalCaches = true
        XCTAssertEqual(p.activeOptInCategoryIDs, ["simulator"])
        XCTAssertEqual(p.engineOptions.categories,
                       CategoryCatalog.defaultCategoryIDs + ["simulator"])
        XCTAssertEqual(p.engineOptions.arguments, [
            "--category", (CategoryCatalog.defaultCategoryIDs + ["simulator"]).joined(separator: ","),
            "--include-global-caches",
        ])
    }
}

final class ReportOnlyPresentationTests: XCTestCase {
    private func item(_ path: String, category: String, bytes: UInt64, safe: Bool,
                      reportOnly: Bool? = nil) -> ScanItem {
        ScanItem(path: path, category: category, bytes: bytes, fileCount: 1, ageDays: 40,
                 safe: safe, reason: "reason", scope: "global", containedBy: nil,
                 pruneOnly: nil, selected: nil, deleted: nil, reportOnly: reportOnly)
    }

    func testReportOnlyItemsAreNeverSelectableEvenIfEngineSaysSafe() {
        let iosBackup = item("/Users/test/Library/Application Support/MobileSync/Backup/dev1",
                             category: "ios-backup", bytes: 4096, safe: true, reportOnly: true)
        let snapshot = item("/TimeMachineSnapshots/com.apple.TimeMachine.2026-01-01-000000.local",
                            category: "time-machine-snapshot", bytes: 2048, safe: true, reportOnly: nil)
        let clean = item("/Users/test/Developer/clean/.build", category: "swift-build",
                         bytes: 1024, safe: true)
        XCTAssertTrue(iosBackup.isReportOnly)
        XCTAssertTrue(snapshot.isReportOnly, "category id alone must mark report-only")
        XCTAssertFalse(clean.isReportOnly)
        XCTAssertFalse(PreviewSelection.isSelectable(iosBackup))
        XCTAssertFalse(PreviewSelection.isSelectable(snapshot))
        XCTAssertTrue(PreviewSelection.isSelectable(clean))

        var preview = PreviewSelection(items: [iosBackup, snapshot, clean])
        preview.toggleItem(path: iosBackup.path)
        preview.toggleItem(path: snapshot.path)
        XCTAssertEqual(preview.selectedCount, 0)
        preview.setCategory("ios-backup", checked: true)
        preview.setCategory("time-machine-snapshot", checked: true)
        XCTAssertEqual(preview.selectedCount, 0)
        XCTAssertFalse(preview.isCategoryChecked("ios-backup"))
        XCTAssertFalse(preview.isCategoryChecked("time-machine-snapshot"))
        XCTAssertTrue(preview.selectableItems(inCategory: "ios-backup").isEmpty)
        XCTAssertTrue(preview.selectableItems(inCategory: "time-machine-snapshot").isEmpty)

        preview.setCategory("swift-build", checked: true)
        XCTAssertEqual(preview.selectedCount, 1)
        XCTAssertEqual(preview.sortedSelectedPaths, [clean.path])
    }

    func testNewCategoryFieldsDecodeAndPresentationShowsSizesCountsAndReportOnly() throws {
        let json = """
        {"schema_version":1,"tool":{"name":"scour","version":"0.1.0","implementation":"swift-cpp"},
        "command":"scan","mode":"report","generated_at":"2026-12-12T00:00:00Z",
        "summary":{"item_count":6,"total_bytes":6144,"reclaimable_bytes":1024,"skipped_bytes":5120,"freed_bytes":0,
                   "by_category":{"simulator":{"item_count":1,"bytes":2048},
                                  "browser-cache":{"item_count":1,"bytes":1024},
                                  "trash":{"item_count":1,"bytes":512},
                                  "installer":{"item_count":1,"bytes":1024},
                                  "ios-backup":{"item_count":1,"bytes":1024},
                                  "time-machine-snapshot":{"item_count":1,"bytes":512}}},
        "items":[
          {"path":"/Users/test/Library/Developer/CoreSimulator/Devices/11111111-2222-3333-4444-555555555555","category":"simulator","bytes":2048,"file_count":5,"age_days":20,"safe":false,"reason":"simulator state is Booted","scope":"global","simulator":{"udid":"11111111-2222-3333-4444-555555555555","state":"Booted","state_known":true,"last_used_at":"2026-11-01T00:00:00Z","runtime":"iOS-18","name":"iPhone 16"}},
          {"path":"/Users/test/Library/Caches/Google/Chrome","category":"browser-cache","bytes":1024,"file_count":3,"age_days":2,"safe":false,"reason":"browser chrome is running; cache not touched","scope":"global","browser":"chrome","browser_running":true},
          {"path":"/Users/test/.Trash/old.zip","category":"trash","bytes":512,"file_count":1,"age_days":40,"safe":false,"reason":"trash item: no age rule given","scope":"global"},
          {"path":"/Users/test/Downloads/old.dmg","category":"installer","bytes":1024,"file_count":1,"age_days":45,"safe":true,"reason":"installer file","scope":"global","installer_type":"dmg"},
          {"path":"/Users/test/Library/Application Support/MobileSync/Backup/dev1","category":"ios-backup","bytes":1024,"file_count":2,"age_days":45,"safe":false,"reason":"report-only","scope":"global","report_only":true,"device_name":"Will's iPhone","device_name_known":true,"backup_date":"2026-10-01T00:00:00Z","backup_date_known":true},
          {"path":"/TimeMachineSnapshots/com.apple.TimeMachine.2026-10-01-000000.local","category":"time-machine-snapshot","bytes":512,"file_count":0,"age_days":45,"safe":false,"reason":"report-only","scope":"global","report_only":true,"snapshot_name":"com.apple.TimeMachine.2026-10-01-000000.local","snapshot_size_known":false}
        ],"errors":[]}
        """
        let result = try JSONDecoder().decode(ScanResult.self, from: Data(json.utf8))
        XCTAssertEqual(result.items.count, 6)
        XCTAssertEqual(result.items[0].simulator?.state, "Booted")
        XCTAssertEqual(result.items[0].simulator?.stateKnown, true)
        XCTAssertEqual(result.items[1].browser, "chrome")
        XCTAssertEqual(result.items[1].browserRunning, true)
        XCTAssertEqual(result.items[3].installerType, "dmg")
        XCTAssertTrue(result.items[4].isReportOnly)
        XCTAssertEqual(result.items[4].deviceName, "Will's iPhone")
        XCTAssertEqual(result.items[5].snapshotName, "com.apple.TimeMachine.2026-10-01-000000.local")
        XCTAssertEqual(result.items[5].snapshotSizeKnown, false)

        let groups = scourCategoryGroups(result.items)
        let simulator = groups.first { $0.category == "simulator" }
        XCTAssertEqual(simulator?.label, "Simulators (Shutdown only)")
        XCTAssertEqual(simulator?.totalBytes, 2048)
        XCTAssertEqual(simulator?.isReportOnly, false)
        let backupGroup = groups.first { $0.category == "ios-backup" }
        XCTAssertEqual(backupGroup?.isReportOnly, true)
        XCTAssertTrue(backupGroup?.safeItems.isEmpty == true)

        let usages = scourCategoryUsages(result: result)
        XCTAssertEqual(usages.count, CategoryCatalog.all.count)
        let simulatorUsage = usages.first { $0.id == "simulator" }!
        XCTAssertTrue(simulatorUsage.hasScanData)
        XCTAssertEqual(simulatorUsage.itemCount, 1)
        XCTAssertEqual(simulatorUsage.bytes, 2048)
        XCTAssertEqual(simulatorUsage.safeItemCount, 0)
        let backupUsage = usages.first { $0.id == "ios-backup" }!
        XCTAssertTrue(backupUsage.descriptor.isReportOnly)
        XCTAssertEqual(backupUsage.itemCount, 1)
        XCTAssertEqual(backupUsage.bytes, 1024)
        XCTAssertEqual(backupUsage.safeItemCount, 0)
        let installerUsage = usages.first { $0.id == "installer" }!
        XCTAssertEqual(installerUsage.itemCount, 1)
        XCTAssertEqual(installerUsage.safeItemCount, 1)
        XCTAssertEqual(installerUsage.safeBytes, 1024)
        XCTAssertFalse(usages.first { $0.id == "swift-build" }!.hasScanData == false)
        XCTAssertEqual(usages.first { $0.id == "swift-build" }!.itemCount, 0)
    }

    func testCategoryUsagesWithoutScanHaveNoData() {
        let usages = scourCategoryUsages(result: nil)
        XCTAssertEqual(usages.count, CategoryCatalog.all.count)
        XCTAssertTrue(usages.allSatisfy { !$0.hasScanData && $0.itemCount == 0 && $0.bytes == 0 })
    }

    func testOrphanLeftoverItemDecodesAndRemainsSelectableOnlyWhenSafe() throws {
        let json = """
        {"path":"/Users/test/Library/Caches/com.acme.gone","category":"orphan-leftover","bytes":512,"file_count":2,"age_days":20,"safe":true,"reason":"orphan leftover of absent app com.acme.gone","scope":"global","owner_app_name":"gone","owner_bundle_id":"com.acme.gone","match_basis":"bundle-id"}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .useDefaultKeys
        let item = try decoder.decode(ScanItem.self, from: Data(json.utf8))
        XCTAssertEqual(item.category, "orphan-leftover")
        XCTAssertEqual(item.ownerAppName, "gone")
        XCTAssertEqual(item.ownerBundleID, "com.acme.gone")
        XCTAssertEqual(item.matchBasis, "bundle-id")
        XCTAssertTrue(PreviewSelection.isSelectable(item))
        var preview = PreviewSelection(items: [item])
        preview.setCategory("orphan-leftover", checked: true)
        XCTAssertEqual(preview.selectedCount, 1)
    }
}
