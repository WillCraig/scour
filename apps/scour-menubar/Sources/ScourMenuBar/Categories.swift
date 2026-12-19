import Foundation

/// Presentation-only catalog of every engine category id merged to main.
/// The engine remains the authority on discovery, safety verdicts, and
/// deletion; this file only mirrors docs/SPEC.md so the menu bar can
/// label groups and pass the exact CLI opt-in flags the engine defines:
///
/// - Default categories: discovered without `--category` when in scope
///   (global-scope ones still require `--include-global-caches`, unless a
///   named root covers `$HOME`).
/// - v1.1 opt-in categories: excluded from the CLI default category set;
///   discovery requires BOTH an explicit category (`--category`) AND the
///   global-scope opt-in (`--include-global-caches`). Listing the category
///   alone never implies global scope.
/// - `browser-cache` and `installer`: in the default category set, global
///   scope (require the global opt-in to be discovered).
/// - `trash`: NEVER default-on; excluded from the default category set and
///   requires an explicit category plus an explicit `--older-than N (> 0)`
///   rule. The UI toggle defaults off and a missing/non-positive age rule
///   blocks scanning.
/// - `orphan-leftover` (issue #6, merged to main): excluded from the default
///   category set, explicit `--category orphan-leftover` plus the global
///   opt-in. Explicitly NOT an uninstaller: only orphaned data whose owning
///   app is absent is ever considered, with fail-closed ownership guards in
///   the engine; the app renders it like any other guarded opt-in category
///   and provides no uninstall UI.
/// - Report-only (`ios-backup`, `time-machine-snapshot`): shown with their
///   sizes/counts but never safe and never selectable for deletion.
enum CategoryDisplayGroup: String, CaseIterable, Identifiable {
    case projectBuild
    case toolCaches
    case v11OptIn
    case orphanLeftovers
    case browserTrashInstallers
    case reportOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .projectBuild: return "Project & build artifacts"
        case .toolCaches: return "Package & tool caches"
        case .v11OptIn: return "v1.1 opt-in categories (double opt-in)"
        case .orphanLeftovers: return "Orphan leftovers (opt-in, not an uninstaller)"
        case .browserTrashInstallers: return "Browser caches, Trash & installers"
        case .reportOnly: return "Report-only (never deleted)"
        }
    }
}

struct CategoryDescriptor: Equatable, Identifiable {
    let id: String
    let label: String
    let group: CategoryDisplayGroup
    /// True when the category is in the CLI default category set.
    let isDefaultCategory: Bool
    /// True for categories whose items live at known global locations
    /// under `$HOME` (global-scope opt-in applies).
    let isGlobalScope: Bool
    /// True when discovery requires an explicit `--category <id>`.
    let requiresExplicitCategory: Bool
    /// True when discovery requires the global-scope opt-in as well.
    let requiresGlobalCachesOptIn: Bool
    /// True when an explicit `--older-than N (> 0)` rule is mandatory.
    let requiresExplicitAgeRule: Bool
    /// True for report-only categories: visible but never safe/deletable.
    let isReportOnly: Bool
    /// Category default age threshold from SPEC (nil = no age gate).
    let defaultAgeDays: Int?
    let detail: String
}

enum CategoryCatalog {
    static let trashID = "trash"
    static let simulatorID = "simulator"
    static let xctestDeviceID = "xctest-device"

    /// Exact CLI `Category.defaultOrder` on main, in order. Kept explicit
    /// so `--category` lists built by the app never drop a default category.
    static let defaultCategoryIDs: [String] = [
        "derived-data", "xcresult", "swift-build", "rust-target", "node-modules", "next-build",
        "git-worktree", "scratch-clone", "homebrew-cache", "cargo-cache", "npm-cache", "pnpm-store",
        "python-cache", "ios-backup", "time-machine-snapshot", "browser-cache", "installer",
    ]

    /// v1.1 categories (issue #4): excluded from the default set; require
    /// explicit `--category` plus the global-scope opt-in.
    static let v11OptInCategoryIDs: [String] = [
        "simulator", "xctest-device", "device-support", "gradle-cache",
        "maven-cache", "bun-cache", "library-caches", "library-logs",
    ]

    /// All explicit-category opt-ins that use the standard double opt-in
    /// (explicit `--category` + global scope), excluding Trash which also
    /// has its own explicit age-rule gate. Includes #24 orphan-leftover
    /// because it is on main as of this slice.
    static let explicitOptInCategoryIDs: [String] = v11OptInCategoryIDs + ["orphan-leftover"]

    /// Report-only categories (issue #8): reported, never deleted.
    static let reportOnlyCategoryIDs: [String] = ["ios-backup", "time-machine-snapshot"]

    static let all: [CategoryDescriptor] = [
        CategoryDescriptor(
            id: "derived-data", label: "DerivedData", group: .projectBuild,
            isDefaultCategory: true, isGlobalScope: true, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 1, detail: "Xcode DerivedData; regenerated on next build"),
        CategoryDescriptor(
            id: "xcresult", label: "Xcode result bundles", group: .projectBuild,
            isDefaultCategory: true, isGlobalScope: false, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: false, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 0, detail: "Xcode .xcresult bundles under the scan roots"),
        CategoryDescriptor(
            id: "swift-build", label: "SwiftPM build directories", group: .projectBuild,
            isDefaultCategory: true, isGlobalScope: false, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: false, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 1, detail: "SwiftPM .build/; regenerated on next build"),
        CategoryDescriptor(
            id: "rust-target", label: "Rust target directories", group: .projectBuild,
            isDefaultCategory: true, isGlobalScope: false, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: false, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 1, detail: "Cargo target/ next to Cargo.toml"),
        CategoryDescriptor(
            id: "node-modules", label: "node_modules", group: .projectBuild,
            isDefaultCategory: true, isGlobalScope: false, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: false, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 0, detail: "node_modules/ next to package.json"),
        CategoryDescriptor(
            id: "next-build", label: "Next.js build output", group: .projectBuild,
            isDefaultCategory: true, isGlobalScope: false, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: false, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 0, detail: ".next/ next to package.json or next.config.*"),
        CategoryDescriptor(
            id: "git-worktree", label: "Stale git worktrees", group: .projectBuild,
            isDefaultCategory: true, isGlobalScope: false, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: false, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 14, detail: "Clean git worktrees past the age threshold; removed via git worktree remove"),
        CategoryDescriptor(
            id: "scratch-clone", label: "Scratch clones", group: .projectBuild,
            isDefaultCategory: true, isGlobalScope: false, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: false, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 14, detail: "Clean scratch clones under scratch_dirs"),
        CategoryDescriptor(
            id: "homebrew-cache", label: "Homebrew cache", group: .toolCaches,
            isDefaultCategory: true, isGlobalScope: true, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 0, detail: "~/Library/Caches/Homebrew"),
        CategoryDescriptor(
            id: "cargo-cache", label: "Cargo cache", group: .toolCaches,
            isDefaultCategory: true, isGlobalScope: true, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 0, detail: "~/.cargo/registry/cache and ~/.cargo/git/checkouts"),
        CategoryDescriptor(
            id: "npm-cache", label: "npm cache", group: .toolCaches,
            isDefaultCategory: true, isGlobalScope: true, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 0, detail: "~/.npm/_cacache"),
        CategoryDescriptor(
            id: "pnpm-store", label: "pnpm store (prune-only)", group: .toolCaches,
            isDefaultCategory: true, isGlobalScope: true, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 0, detail: "Prune-only via `pnpm store prune`; never wholesale-deleted"),
        CategoryDescriptor(
            id: "python-cache", label: "Python caches", group: .toolCaches,
            isDefaultCategory: true, isGlobalScope: true, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 0, detail: "uv cache (~/.cache/uv) and pip cache"),
        CategoryDescriptor(
            id: "simulator", label: "Simulators (Shutdown only)", group: .v11OptIn,
            isDefaultCategory: false, isGlobalScope: true, requiresExplicitCategory: true,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 7, detail: "Shutdown CoreSimulator devices past recency threshold; deleted via simctl"),
        CategoryDescriptor(
            id: "xctest-device", label: "XCTest devices", group: .v11OptIn,
            isDefaultCategory: false, isGlobalScope: true, requiresExplicitCategory: true,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 7, detail: "XCTest devices (known Shutdown only) past recency threshold"),
        CategoryDescriptor(
            id: "device-support", label: "iOS DeviceSupport", group: .v11OptIn,
            isDefaultCategory: false, isGlobalScope: true, requiresExplicitCategory: true,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 30, detail: "Superseded iOS DeviceSupport versions; newest is never deleted"),
        CategoryDescriptor(
            id: "gradle-cache", label: "Gradle caches", group: .v11OptIn,
            isDefaultCategory: false, isGlobalScope: true, requiresExplicitCategory: true,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 0, detail: "~/.gradle/caches; regenerated on demand"),
        CategoryDescriptor(
            id: "maven-cache", label: "Maven repository cache", group: .v11OptIn,
            isDefaultCategory: false, isGlobalScope: true, requiresExplicitCategory: true,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 0, detail: "~/.m2/repository"),
        CategoryDescriptor(
            id: "bun-cache", label: "Bun install cache", group: .v11OptIn,
            isDefaultCategory: false, isGlobalScope: true, requiresExplicitCategory: true,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 0, detail: "~/.bun/install/cache"),
        CategoryDescriptor(
            id: "library-caches", label: "Per-app Library caches", group: .v11OptIn,
            isDefaultCategory: false, isGlobalScope: true, requiresExplicitCategory: true,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 14, detail: "~/Library/Caches/* excluding Homebrew/pip; running apps refused"),
        CategoryDescriptor(
            id: "library-logs", label: "Per-app Library logs", group: .v11OptIn,
            isDefaultCategory: false, isGlobalScope: true, requiresExplicitCategory: true,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 30, detail: "~/Library/Logs/* past age threshold"),
        CategoryDescriptor(
            id: "orphan-leftover", label: "Orphan app leftovers (not an uninstaller)", group: .orphanLeftovers,
            isDefaultCategory: false, isGlobalScope: true, requiresExplicitCategory: true,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 0, detail: "Direct children of five user Library locations whose owning app is absent; bundle-id correspondence only, fail-closed; never an uninstaller"),
        CategoryDescriptor(
            id: "browser-cache", label: "Browser caches", group: .browserTrashInstallers,
            isDefaultCategory: true, isGlobalScope: true, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 0, detail: "Enumerated Safari/Chrome/Firefox/Arc caches only; running browsers refused"),
        CategoryDescriptor(
            id: "trash", label: "Trash (explicit age rule required)", group: .browserTrashInstallers,
            isDefaultCategory: false, isGlobalScope: true, requiresExplicitCategory: true,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: true, isReportOnly: false,
            defaultAgeDays: nil, detail: "~/.Trash direct children; never default-on, needs --category trash and --older-than > 0"),
        CategoryDescriptor(
            id: "installer", label: "Installer leftovers (.dmg/.pkg/.iso)", group: .browserTrashInstallers,
            isDefaultCategory: true, isGlobalScope: true, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: false,
            defaultAgeDays: 30, detail: "Installer files directly in ~/Downloads or ~/Desktop"),
        CategoryDescriptor(
            id: "ios-backup", label: "iOS device backups (report-only)", group: .reportOnly,
            isDefaultCategory: true, isGlobalScope: true, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: true,
            defaultAgeDays: 0, detail: "Report-only; never auto-deleted by scour"),
        CategoryDescriptor(
            id: "time-machine-snapshot", label: "Time Machine local snapshots (report-only)", group: .reportOnly,
            isDefaultCategory: true, isGlobalScope: true, requiresExplicitCategory: false,
            requiresGlobalCachesOptIn: true, requiresExplicitAgeRule: false, isReportOnly: true,
            defaultAgeDays: 0, detail: "Report-only; thin manually via tmutil (scour never deletes)"),
    ]

    private static let byID: [String: CategoryDescriptor] = {
        Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    }()

    static func descriptor(for id: String) -> CategoryDescriptor? { byID[id] }

    static func label(for id: String) -> String { byID[id]?.label ?? id }

    static func isReportOnly(_ id: String) -> Bool { byID[id]?.isReportOnly ?? false }

    static func isOptIn(_ id: String) -> Bool {
        guard let d = byID[id] else { return false }
        return d.requiresExplicitCategory
    }

    static func descriptors(in group: CategoryDisplayGroup) -> [CategoryDescriptor] {
        all.filter { $0.group == group }
    }

    static var v11OptInDescriptors: [CategoryDescriptor] {
        v11OptInCategoryIDs.compactMap { byID[$0] }
    }

    static var explicitOptInDescriptors: [CategoryDescriptor] {
        explicitOptInCategoryIDs.compactMap { byID[$0] }
    }

    static var reportOnlyDescriptors: [CategoryDescriptor] {
        reportOnlyCategoryIDs.compactMap { byID[$0] }
    }
}

/// Engine invocation options common to scan, clean dry-run preview, and
/// clean --apply. Keeping one value means a selection is always re-checked
/// with the exact same discovery/category/scope/age rules as the scan.
struct EngineScanOptions: Equatable, Sendable {
    var categories: [String]? = nil
    var olderThanDays: Int? = nil
    var includeGlobalCaches: Bool = false

    var arguments: [String] {
        var args: [String] = []
        if let categories, !categories.isEmpty {
            args += ["--category", categories.joined(separator: ",")]
        }
        if let olderThanDays {
            args += ["--older-than", "\(olderThanDays)"]
        }
        if includeGlobalCaches {
            args += ["--include-global-caches"]
        }
        return args
    }
}

/// Menu-bar scan preferences mirroring CLI opt-ins. Every opt-in defaults
/// off, and Trash is never default-on: it needs both an explicit toggle
/// and an explicit positive age rule before it can be passed to the engine.
struct ScanPreferences: Equatable {
    var includeGlobalCaches: Bool = false
    /// Explicitly enabled v1.1 opt-in category ids (out of the CLI default set).
    var enabledOptInCategories: Set<String> = []
    /// Trash is never default-on (explicit opt-in + age rule only).
    var trashEnabled: Bool = false
    /// Explicit `--older-than` rule; > 0 is mandatory when Trash is enabled.
    var trashAgeDays: Int? = nil

    var activeOptInCategoryIDs: [String] {
        CategoryCatalog.explicitOptInCategoryIDs.filter { enabledOptInCategories.contains($0) }
    }

    /// True when the app must pass an explicit `--category` list (v1.1
    /// categories and Trash are excluded from the CLI default category set).
    var usesExplicitCategoryList: Bool {
        !activeOptInCategoryIDs.isEmpty || trashEnabled
    }

    var validationError: String? {
        guard trashEnabled else { return nil }
        guard let days = trashAgeDays, days > 0 else {
            return "Trash is off by default and has no default age rule. Enter a positive age rule (> 0 days) to pass --older-than N; never blind-empty Trash."
        }
        return nil
    }

    /// Category ids passed to `--category` when an explicit list is needed.
    var enabledCategoryIDs: [String] {
        var ids = CategoryCatalog.defaultCategoryIDs
        ids.append(contentsOf: activeOptInCategoryIDs)
        if trashEnabled, let days = trashAgeDays, days > 0 {
            ids.append(CategoryCatalog.trashID)
        }
        return ids
    }

    var engineOptions: EngineScanOptions {
        let categories: [String]? = usesExplicitCategoryList ? enabledCategoryIDs : nil
        let older: Int? = {
            guard trashEnabled, let days = trashAgeDays, days > 0 else { return nil }
            return days
        }()
        return EngineScanOptions(
            categories: categories,
            olderThanDays: older,
            includeGlobalCaches: includeGlobalCaches)
    }

    /// Whether a category's discovery requirements are currently met by
    /// the selected preferences (presentation only; the engine still
    /// decides verdicts and scope confinement).
    func discoveryRequirementMet(for id: String) -> Bool {
        guard let d = CategoryCatalog.descriptor(for: id) else { return false }
        if d.requiresExplicitCategory {
            if id == CategoryCatalog.trashID {
                if !trashEnabled || validationError != nil { return false }
            } else if !enabledOptInCategories.contains(id) {
                return false
            }
        }
        if d.requiresGlobalCachesOptIn && !includeGlobalCaches {
            return false
        }
        return true
    }
}

/// Presentation row for the category overview: catalog metadata plus the
/// latest scan's non-contained counts/bytes from `summary.by_category`.
struct CategoryUsage: Identifiable, Equatable {
    let descriptor: CategoryDescriptor
    let hasScanData: Bool
    let itemCount: Int
    let bytes: UInt64
    let safeItemCount: Int
    let safeBytes: UInt64

    var id: String { descriptor.id }
}

func scourCategoryUsages(result: ScanResult?) -> [CategoryUsage] {
    let byCategory = result?.summary.byCategory ?? [:]
    return CategoryCatalog.all.map { desc in
        let summary = byCategory[desc.id]
        let items = result?.items.filter { $0.category == desc.id && $0.containedBy == nil } ?? []
        let safeItems = items.filter { $0.safe && !$0.isReportOnly }
        return CategoryUsage(
            descriptor: desc,
            hasScanData: result != nil,
            itemCount: summary?.itemCount ?? items.count,
            bytes: summary?.bytes ?? items.reduce(UInt64(0)) { $0 + $1.bytes },
            safeItemCount: safeItems.count,
            safeBytes: safeItems.reduce(UInt64(0)) { $0 + $1.bytes })
    }
}
