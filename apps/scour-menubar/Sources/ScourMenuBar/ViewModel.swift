import Foundation

enum EngineUIStatus: Equatable {
    case checking
    case missing
    case incompatible(String)
    case ready(path: String)
}

enum RunPhase: Equatable {
    case idle
    case scanning
    case cleaning
}

struct ProgressSnapshot: Equatable {
    var phase: String
    var itemsScanned: Int
    var bytesFound: UInt64
    var currentPath: String?
    var percent: Double?
    var currentBytes: UInt64?
    var currentFiles: UInt64?

    init(_ e: ProgressEvent) {
        phase = e.phase
        itemsScanned = e.itemsScanned
        bytesFound = e.bytesFound
        currentPath = e.currentPath
        percent = e.percent
        currentBytes = e.currentBytes
        currentFiles = e.currentFiles
    }
}

/// Pure reducer over the engine's deletion-event stream: the audit
/// trail is built ONLY from engine-confirmed events (S4: no optimistic
/// UI, mid-apply kills leave an honest audit).
struct CleanRunState: Equatable {
    var startedCount = 0
    var deleted: [AuditItem] = []
    var failed: [AuditItem] = []
    var skipped: [AuditItem] = []
    var terminalFreedBytes: UInt64?
    var lastErrorMessage: String?

    var totalResolved: Int { deleted.count + failed.count + skipped.count }
    var confirmedFreedBytes: UInt64 { deleted.reduce(UInt64(0)) { $0 + $1.bytesFreed } }

    mutating func apply(_ e: ProgressEvent) {
        guard let kind = e.kind else { return }
        switch kind {
        case .progress:
            break
        case .error:
            lastErrorMessage = e.message ?? e.path
        case .done, .cleanCompleted:
            terminalFreedBytes = e.freedBytes
        case .itemDeleteStarted:
            startedCount += 1
        case .itemDeleted:
            deleted.append(AuditItem(path: e.path ?? "", category: e.category, bytes: e.bytes ?? 0,
                                     bytesFreed: e.bytesFreed ?? 0, verdict: "deleted", reason: nil))
        case .itemDeleteFailed:
            failed.append(AuditItem(path: e.path ?? "", category: e.category, bytes: e.bytes ?? 0,
                                    bytesFreed: 0, verdict: "failed", reason: e.reason))
        case .itemSkippedUnsafe:
            skipped.append(AuditItem(path: e.path ?? "", category: e.category, bytes: e.bytes ?? 0,
                                     bytesFreed: 0, verdict: "skipped_unsafe", reason: e.reason))
        }
    }
}

struct ConfirmModel: Equatable {
    var items: [ScanItem]
    var countedBytes: UInt64
    var grossBytes: UInt64
    var selectionFilePath: String
    var options: EngineScanOptions = EngineScanOptions()
}

struct CompletionSummary: Equatable {
    var freedBytes: UInt64
    var entryId: String
    var deleted: [AuditItem]
    var failed: [AuditItem]
    var skipped: [AuditItem]
    var partial: Bool
}

@MainActor
final class ScourViewModel: ObservableObject {
    @Published var engineStatus: EngineUIStatus = .checking
    @Published var diskFreeBytes: UInt64?
    @Published var scanResult: ScanResult?
    @Published var lastScanRecord: LastScanRecord?
    @Published var doctor: DoctorResult?
    @Published var attention: [AttentionItem] = []
    @Published var phase: RunPhase = .idle
    @Published var progress: ProgressSnapshot?
    @Published var lastLiveError: String?
    @Published var errorMessage: String?
    @Published var sheetErrorMessage: String?

    @Published var preview: PreviewSelection?
    @Published var previewRefusedCount = 0
    @Published var showPreview = false
    @Published var confirmModel: ConfirmModel?
    @Published var showConfirm = false
    @Published var completion: CompletionSummary?
    @Published var cleanState = CleanRunState()
    @Published var cleanTotal: Int = 0

    @Published var auditEntries: [AuditEntry] = []
    @Published var launchState: LaunchAtLoginState = .disabled
    @Published var launchErrorMessage: String?

    /// Category opt-ins mirroring the CLI. Everything defaults off:
    /// v1.1 categories are double opt-in, Trash is never default-on and
    /// requires an explicit positive age rule.
    @Published var scanPreferences = ScanPreferences()
    @Published var trashAgeText: String = ""
    private(set) var scanOptionsUsed: EngineScanOptions?

    let paths: AppPaths
    private let auditStore: AuditStore
    private let lastScanStore: LastScanStore
    private let notifier: any CleanNotifier
    private let defaults: UserDefaults
    private let explicitOverride: String?
    private let searchDirs: [String]
    private let bundledCandidates: [String]
    private var activeClient: EngineClient?

    init(
        engineOverride: String? = nil,
        supportDir: URL? = nil,
        notifier: any CleanNotifier = UserNotificationCleanNotifier(),
        defaults: UserDefaults = .standard,
        searchDirs: [String]? = nil,
        bundledCandidates: [String]? = nil
    ) {
        self.paths = AppPaths(supportDir: supportDir ?? AppPaths.defaultSupportDir())
        self.auditStore = AuditStore(paths: self.paths)
        self.lastScanStore = LastScanStore(paths: self.paths)
        self.notifier = notifier
        self.defaults = defaults
        self.explicitOverride = engineOverride
        self.searchDirs = searchDirs ?? EngineLocator.defaultSearchDirs(
            environmentPath: ProcessInfo.processInfo.environment["PATH"],
            homeDir: NSHomeDirectory())
        self.bundledCandidates = bundledCandidates ?? EngineLocator.bundledCandidates(bundlePath: Bundle.main.bundlePath)
    }

    // MARK: - derived status (status item)

    var isReady: Bool {
        if case .ready = engineStatus { return true }
        return false
    }

    var isRunning: Bool { phase != .idle }

    var canScan: Bool {
        isReady && !isRunning && scanPreferences.validationError == nil
    }
    var canClean: Bool {
        canScan && (scanResult?.items.contains(where: { $0.safe && !$0.isReportOnly }) == true)
    }

    var scanValidationError: String? { scanPreferences.validationError }

    func setIncludeGlobalCaches(_ on: Bool) {
        scanPreferences.includeGlobalCaches = on
    }

    func setOptInCategory(_ id: String, enabled: Bool) {
        guard CategoryCatalog.explicitOptInCategoryIDs.contains(id) else { return }
        if enabled {
            scanPreferences.enabledOptInCategories.insert(id)
        } else {
            scanPreferences.enabledOptInCategories.remove(id)
        }
    }

    func setTrashEnabled(_ on: Bool) {
        scanPreferences.trashEnabled = on
        if on {
            scanPreferences.trashAgeDays = Int(trashAgeText.trimmingCharacters(in: .whitespaces))
        }
    }

    func setTrashAgeText(_ text: String) {
        trashAgeText = text
        scanPreferences.trashAgeDays = Int(text.trimmingCharacters(in: .whitespaces))
    }

    var statusTitle: String {
        switch engineStatus {
        case .checking:
            return "Scour"
        case .missing:
            return "Scour — no engine"
        case .incompatible:
            return "Scour — engine issue"
        case .ready:
            switch phase {
            case .scanning:
                return "Scanning…"
            case .cleaning:
                return "Cleaning…"
            case .idle:
                break
            }
            if !attention.isEmpty { return "Attention" }
            let free = diskFreeBytes.map { ScourFormat.bytes($0) }
            let reclaim = (scanResult?.summary.reclaimableBytes ?? lastScanRecord?.reclaimableBytes).map { ScourFormat.bytes($0) }
            if let free, let reclaim { return "\(free) free · \(reclaim) reclaimable" }
            if let free { return "\(free) free" }
            return "Scour"
        }
    }

    var statusIconName: String {
        switch engineStatus {
        case .checking, .missing:
            return "internaldrive"
        case .incompatible:
            return "exclamationmark.circle"
        case .ready:
            switch phase {
            case .scanning:
                return "magnifyingglass"
            case .cleaning:
                return "trash"
            case .idle:
                if !attention.isEmpty { return "exclamationmark.triangle.fill" }
                return "internaldrive"
            }
        }
    }

    // MARK: - lifecycle

    func bootstrap() async {
        refreshDiskFree()
        loadPersisted()
        await refreshEngine()
        refreshDiskFree()
    }

    func loadPersisted() {
        auditEntries = auditStore.loadEntries()
        lastScanRecord = lastScanStore.load()
        launchState = LaunchAtLogin.current()
    }

    func refreshDiskFree() {
        diskFreeBytes = scourDiskFreeBytes()
    }

    private func locateEngine() -> String? {
        let override = explicitOverride ?? defaults.string(forKey: EngineLocator.overrideDefaultsKey)
        return EngineLocator.locate(overridePath: override, bundledCandidates: bundledCandidates, searchDirs: searchDirs)
    }

    /// The engine path currently in effect (for the settings field).
    var configuredOverridePath: String {
        explicitOverride ?? defaults.string(forKey: EngineLocator.overrideDefaultsKey) ?? ""
    }

    func setEngineOverride(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            defaults.removeObject(forKey: EngineLocator.overrideDefaultsKey)
        } else {
            defaults.set(trimmed, forKey: EngineLocator.overrideDefaultsKey)
        }
    }

    func refreshEngine() async {
        engineStatus = .checking
        guard let binary = locateEngine() else {
            engineStatus = .missing
            doctor = nil
            attention = []
            return
        }
        let factory: @Sendable (String) -> EngineClient = { EngineClient(binary: $0) }
        let availability = await EngineGate.check(binary: binary, makeClient: factory)
        switch availability {
        case .ready(let path, _):
            engineStatus = .ready(path: path)
            await refreshDoctor()
        case .missing:
            engineStatus = .missing
        case .incompatible(let reason):
            engineStatus = .incompatible(reason)
        }
    }

    func refreshDoctor() async {
        guard let client = makeClient() else { return }
        do {
            let result = try await client.doctor()
            doctor = result
            attention = scourDoctorAttention(checks: result.checks)
        } catch let e as EngineError {
            if case .schemaMismatch(let m) = e {
                engineStatus = .incompatible(m)
            } else {
                errorMessage = "Doctor check failed: \(EngineGate.describe(e))"
            }
        } catch {
            errorMessage = "Doctor check failed: \(error.localizedDescription)"
        }
    }

    private func makeClient() -> EngineClient? {
        guard case .ready(let path) = engineStatus else { return nil }
        let client = EngineClient(binary: path)
        activeClient = client
        return client
    }

    func cancelCurrentRun() {
        activeClient?.cancelCurrent()
    }

    // MARK: - progress events

    private func applyProgress(_ e: ProgressEvent) {
        progress = ProgressSnapshot(e)
        if let kind = e.kind {
            switch kind {
            case .progress, .done:
                break
            case .error:
                lastLiveError = e.message ?? e.path
            case .cleanCompleted, .itemDeleteStarted, .itemDeleted, .itemDeleteFailed, .itemSkippedUnsafe:
                cleanState.apply(e)
            }
        }
    }

    private func eventHandler() -> @Sendable (ProgressEvent) -> Void {
        { [self] ev in
            Task { @MainActor in
                self.applyProgress(ev)
            }
        }
    }

    // MARK: - scan (S3)

    func runScan() async {
        if let validation = scanPreferences.validationError {
            errorMessage = validation
            return
        }
        guard canScan, let client = makeClient() else { return }
        let options = scanPreferences.engineOptions
        phase = .scanning
        progress = nil
        lastLiveError = nil
        errorMessage = nil
        defer { phase = .idle; activeClient = nil }
        do {
            let (result, _) = try await client.scan(options: options, onEvent: eventHandler())
            scanResult = result
            scanOptionsUsed = options
            completion = nil
            let record = LastScanRecord(result: result)
            lastScanRecord = record
            try? lastScanStore.save(record)
        } catch let e as EngineError {
            handleRunError(e, cancelledMessage: "Scan cancelled.")
        } catch {
            errorMessage = "Scan failed: \(error.localizedDescription)"
        }
    }

    private func handleRunError(_ e: EngineError, cancelledMessage: String) {
        switch e {
        case .cancelled:
            errorMessage = cancelledMessage
            progress = nil
        case .schemaMismatch(let m):
            engineStatus = .incompatible(m)
            errorMessage = m
        case .timedOut:
            errorMessage = "Engine timed out."
        case .launchFailed(let m):
            errorMessage = "Could not run engine: \(m)"
        case .exitFailure(let code, let m):
            errorMessage = "Engine exited \(code): \(m)"
        }
    }

    // MARK: - preview (S4 step 1: engine dry-run, selection-aware)

    func startPreview() async {
        guard canClean, let scanResult, let client = makeClient() else { return }
        phase = .scanning
        progress = nil
        sheetErrorMessage = nil
        defer { phase = .idle; activeClient = nil }
        // Re-run the engine's fresh dry-run with the exact same category,
        // scope and age options that produced the scan (global/v1.1/Trash
        // selections must remain discoverable and subject to the same rule).
        let options = scanOptionsUsed ?? EngineScanOptions()
        let scanSafePaths = scanResult.items.filter { $0.safe && !$0.isReportOnly }.map(\.path).sorted()
        do {
            let spec = SelectionFileSpec(paths: scanSafePaths)
            let url = try auditStore.writeSelectionFile(spec: spec, timestamp: scourTimestamp())
            let (result, _) = try await client.cleanDryRun(selectionFile: url.path, options: options, onEvent: eventHandler())
            preview = PreviewSelection(items: result.items)
            let byPath = Dictionary(uniqueKeysWithValues: result.items.map { ($0.path, $0) })
            previewRefusedCount = scanSafePaths.filter { path in
                guard let item = byPath[path] else { return true }
                return !item.safe
            }.count
            showPreview = true
        } catch let e as EngineError {
            sheetErrorMessage = "Preview failed: \(EngineGate.describe(e))"
            if case .schemaMismatch(let m) = e { engineStatus = .incompatible(m) }
        } catch {
            sheetErrorMessage = "Preview failed: \(error.localizedDescription)"
        }
    }

    func previewToggleItem(path: String) {
        preview?.toggleItem(path: path)
    }

    func previewSetCategory(_ category: String, checked: Bool) {
        preview?.setCategory(category, checked: checked)
    }

    func cancelPreview() {
        preview = nil
        previewRefusedCount = 0
        showPreview = false
        confirmModel = nil
        showConfirm = false
        sheetErrorMessage = nil
    }

    // MARK: - confirm (S4 step 2: engine dry-run of the exact selection)

    func confirmSelection() async {
        guard let preview, preview.selectedCount > 0, let client = makeClient() else { return }
        phase = .scanning
        sheetErrorMessage = nil
        defer { phase = .idle; activeClient = nil }
        let options = scanOptionsUsed ?? EngineScanOptions()
        do {
            let spec = SelectionFileSpec(paths: preview.sortedSelectedPaths)
            let url = try auditStore.writeSelectionFile(spec: spec, timestamp: scourTimestamp())
            let (result, _) = try await client.cleanDryRun(selectionFile: url.path, options: options, onEvent: eventHandler())
            // The engine marks only explicitly selected paths `selected`,
            // but on --apply it also deletes (and emits item_deleted for)
            // items contained inside a selected parent. Name those in
            // the confirm sheet too, or "exactly these items" undercounts
            // what will be deleted. Counted bytes already dedupe them.
            let selectedPaths = Set(result.items.filter { $0.selected == true && $0.safe && !$0.isReportOnly }.map(\.path))
            let intended = result.items.filter { item in
                guard item.safe, !item.isReportOnly else { return false }
                if selectedPaths.contains(item.path) { return true }
                if let parent = item.containedBy { return selectedPaths.contains(parent) }
                return false
            }
            confirmModel = ConfirmModel(
                items: intended,
                countedBytes: ScanSummary.countedBytes(of: intended),
                grossBytes: intended.reduce(UInt64(0)) { $0 + $1.bytes },
                selectionFilePath: url.path,
                options: options)
            showConfirm = true
        } catch let e as EngineError {
            sheetErrorMessage = "Selection check failed: \(EngineGate.describe(e))"
            if case .schemaMismatch(let m) = e { engineStatus = .incompatible(m) }
        } catch {
            sheetErrorMessage = "Selection check failed: \(error.localizedDescription)"
        }
    }

    func cancelConfirm() {
        confirmModel = nil
        showConfirm = false
    }

    // MARK: - apply (S4 steps 3–4: engine --apply + audit + one notification)

    func confirmClean() async {
        guard let model = confirmModel, isReady, !isRunning, let client = makeClient() else { return }
        showConfirm = false
        showPreview = false
        preview = nil
        confirmModel = nil
        completion = nil
        errorMessage = nil
        cleanState = CleanRunState()
        cleanTotal = model.items.count
        phase = .cleaning
        progress = nil
        await runApply(client: client, model: model)
        phase = .idle
        activeClient = nil
    }

    private func runApply(client: EngineClient, model: ConfirmModel) async {
        do {
            let (result, output) = try await client.cleanApply(selectionFile: model.selectionFilePath, options: model.options, onEvent: eventHandler())
            // Rebuild run state deterministically from the full ordered
            // event list returned by the client.
            var state = CleanRunState()
            for e in output.events { state.apply(e) }
            cleanState = state
            let entry = AuditEntry(
                id: UUID().uuidString, timestamp: scourISO8601Now(), partial: false,
                freedBytes: result.summary.freedBytes,
                deleted: state.deleted, failed: state.failed, skipped: state.skipped)
            let auditError = persistAudit(entry)
            completion = CompletionSummary(
                freedBytes: result.summary.freedBytes, entryId: entry.id,
                deleted: state.deleted, failed: state.failed, skipped: state.skipped, partial: false)
            if let auditError { errorMessage = auditError }
            scanResult = nil
            refreshDiskFree()
            await notifier.notifyCleanCompleted(freedBytes: result.summary.freedBytes)
        } catch let e as EngineError {
            if case .cancelled(let events) = e {
                var state = CleanRunState()
                for ev in events { state.apply(ev) }
                cleanState = state
                finishPartialClean(state: state, message: "Clean cancelled. The engine was stopped; the audit below reflects only engine-confirmed deletions.")
            } else {
                // Mid-apply failure: audit whatever the live event
                // stream confirmed before the failure (may be nothing).
                finishPartialClean(state: cleanState, message: "Clean failed: \(EngineGate.describe(e)). The audit below reflects only engine-confirmed deletions.")
                if case .schemaMismatch(let m) = e { engineStatus = .incompatible(m) }
            }
        } catch {
            finishPartialClean(state: cleanState, message: "Clean failed: \(error.localizedDescription)")
        }
    }

    private func finishPartialClean(state: CleanRunState, message: String) {
        if state.totalResolved > 0 {
            let entry = AuditEntry(
                id: UUID().uuidString, timestamp: scourISO8601Now(), partial: true,
                freedBytes: state.confirmedFreedBytes,
                deleted: state.deleted, failed: state.failed, skipped: state.skipped)
            let auditError = persistAudit(entry)
            errorMessage = message + (auditError.map { " (\($0))" } ?? "")
            scanResult = nil
            refreshDiskFree()
        } else {
            errorMessage = message
        }
    }

    /// Returns a displayable error string if the audit write failed.
    private func persistAudit(_ entry: AuditEntry) -> String? {
        do {
            try auditStore.append(entry)
            auditEntries = auditStore.loadEntries()
            return nil
        } catch {
            return "Audit write failed: \(error.localizedDescription)"
        }
    }

    func dismissCompletion() {
        completion = nil
    }

    // MARK: - preferences (S5 essentials)

    func setLaunchAtLogin(_ on: Bool) {
        launchErrorMessage = nil
        do {
            launchState = try LaunchAtLogin.setEnabled(on)
        } catch let e as LaunchAtLoginError {
            if case .message(let m) = e { launchErrorMessage = m }
            launchState = LaunchAtLogin.current()
        } catch {
            launchErrorMessage = error.localizedDescription
            launchState = LaunchAtLogin.current()
        }
    }
}
