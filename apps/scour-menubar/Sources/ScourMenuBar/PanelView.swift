import AppKit
import SwiftUI

struct CategoryGroup: Identifiable {
    var category: String
    var items: [ScanItem]
    var id: String { category }
    var descriptor: CategoryDescriptor? { CategoryCatalog.descriptor(for: category) }
    var label: String { descriptor?.label ?? category }
    var isReportOnly: Bool {
        descriptor?.isReportOnly == true || items.contains { $0.isReportOnly }
    }
    var totalBytes: UInt64 { items.reduce(UInt64(0)) { $0 + $1.bytes } }
    var safeItems: [ScanItem] { items.filter { $0.safe && !$0.isReportOnly } }
    var safeBytes: UInt64 { safeItems.reduce(UInt64(0)) { $0 + $1.bytes } }
}

func scourCategoryGroups(_ items: [ScanItem]) -> [CategoryGroup] {
    var byCat: [String: [ScanItem]] = [:]
    for item in items { byCat[item.category, default: []].append(item) }
    return byCat.map { CategoryGroup(category: $0.key, items: $0.value) }
        .sorted { a, b in
            if a.totalBytes != b.totalBytes { return a.totalBytes > b.totalBytes }
            return a.category < b.category
        }
}

struct PanelView: View {
    @EnvironmentObject var vm: ScourViewModel
    @State private var enginePathText: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                headerStats
                engineBanners
                attentionBanners
                if let error = vm.errorMessage {
                    banner(icon: "exclamationmark.triangle.fill", tint: .red, text: error)
                }
                if vm.isRunning || vm.progress != nil {
                    progressCard
                }
                actionRow
                categoryOptionsSection
                categoryCatalogSection
                if let result = vm.scanResult {
                    scanResults(result)
                } else if vm.completion == nil {
                    Text("Run a scan to see reclaimable space and per-item verdicts.")
                        .foregroundStyle(.secondary)
                }
                if let completion = vm.completion {
                    completionCard(completion)
                }
                auditHistory
                doctorSection
                settingsSection
                footerRow
            }
            .padding(14)
        }
        .frame(width: 400, height: 540)
        .task { await vm.bootstrap() }
        .onAppear { enginePathText = vm.configuredOverridePath }
        .sheet(isPresented: $vm.showPreview) {
            PreviewView()
        }
    }

    // MARK: - sections

    private var headerStats: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Disk free")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(vm.diskFreeBytes.map { ScourFormat.bytes($0) } ?? "—")
                    .font(.headline)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Reclaimable (last scan)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(reclaimableText)
                    .font(.headline)
            }
            Spacer()
            if let record = vm.lastScanRecord, !record.generatedAt.isEmpty {
                Text(record.generatedAt)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var reclaimableText: String {
        if let bytes = vm.scanResult?.summary.reclaimableBytes ?? vm.lastScanRecord?.reclaimableBytes {
            return ScourFormat.bytes(bytes)
        }
        return "—"
    }

    @ViewBuilder
    private var engineBanners: some View {
        switch vm.engineStatus {
        case .checking:
            banner(icon: "hourglass", tint: .secondary, text: "Checking engine…")
        case .missing:
            banner(icon: "exclamationmark.triangle.fill", tint: .orange,
                   text: "Scour engine not found. Build scour (swift build -c release), install it on PATH, bundle it as a helper, or set its path below. Scanning and cleaning stay disabled.")
        case .incompatible(let reason):
            banner(icon: "exclamationmark.octagon.fill", tint: .red,
                   text: "Engine incompatible: \(reason) All actions are disabled.")
        case .ready:
            EmptyView()
        }
    }

    @ViewBuilder
    private var attentionBanners: some View {
        ForEach(vm.attention) { item in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(item.title).font(.subheadline).bold()
                }
                Text(item.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if item.showsFDASettingsButton {
                    Button("Open Full Disk Access settings") {
                        if let url = URL(string: scourFDASettingsURLString) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func banner(icon: String, tint: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).font(.caption)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let percent = vm.progress?.percent {
                    ProgressView(value: percent, total: 100)
                        .frame(width: 170)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 170, alignment: .leading)
                }
                Text(progressHeadline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let p = vm.progress {
                Text(progressDetail(p))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(p.currentPath ?? "")
            }
            if let err = vm.lastLiveError {
                Text(err).font(.caption2).foregroundStyle(.orange).lineLimit(2)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }

    private var progressHeadline: String {
        switch vm.phase {
        case .scanning:
            return "Scanning…"
        case .cleaning:
            return "Cleaning \(vm.cleanState.totalResolved)/\(vm.cleanTotal)…"
        case .idle:
            return "Working…"
        }
    }

    private func progressDetail(_ p: ProgressSnapshot) -> String {
        var parts = ["\(p.itemsScanned) scanned", "\(ScourFormat.bytes(p.bytesFound)) found"]
        if let current = p.currentPath {
            parts.append(current)
        }
        if let currentBytes = p.currentBytes, let currentFiles = p.currentFiles {
            parts.append("current item: \(ScourFormat.bytes(currentBytes)), \(currentFiles) files")
        }
        return parts.joined(separator: " · ")
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            Button {
                Task { await vm.runScan() }
            } label: {
                Label("Scan now", systemImage: "magnifyingglass")
            }
            .disabled(!vm.canScan)
            .help("Run scour scan with live progress")

            if vm.isRunning {
                Button(role: .destructive) {
                    vm.cancelCurrentRun()
                } label: {
                    Label("Cancel", systemImage: "xmark.circle")
                }
                .help("Terminate the engine subprocess")
            }

            Spacer()

            Button {
                Task { await vm.refreshDoctor() }
            } label: {
                Label("Doctor", systemImage: "stethoscope")
            }
            .disabled(!vm.isReady || vm.isRunning)
            .help("Re-run scour doctor")

            Button {
                Task { await vm.startPreview() }
            } label: {
                Label("Review cleanup…", systemImage: "trash")
            }
            .disabled(!vm.canClean)
            .help("Dry-run preview first; nothing is deleted without confirmation")
        }
    }

    // MARK: - category opt-ins (mirrors CLI flags exactly)

    private var categoryOptionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Scan opt-ins")
                .font(.caption).bold()
            Toggle(isOn: Binding(
                get: { vm.scanPreferences.includeGlobalCaches },
                set: { vm.setIncludeGlobalCaches($0) })) {
                Text("Include global caches (--include-global-caches)")
                    .font(.caption)
            }
            .toggleStyle(.checkbox)
            .disabled(vm.isRunning)
            Text("Global locations (browser caches, installers, report-only backups, Homebrew/Cargo/npm/pip caches) and every v1.1 opt-in category require this explicit opt-in. Selecting a category never enables global scope.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            ForEach(CategoryCatalog.explicitOptInDescriptors) { desc in
                Toggle(isOn: Binding(
                    get: { vm.scanPreferences.enabledOptInCategories.contains(desc.id) },
                    set: { vm.setOptInCategory(desc.id, enabled: $0) })) {
                    HStack(spacing: 4) {
                        Text(desc.label).font(.caption)
                        Text(desc.id).font(.caption2).monospaced().foregroundStyle(.secondary)
                        if desc.requiresGlobalCachesOptIn && !vm.scanPreferences.includeGlobalCaches {
                            Text("needs global opt-in")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(vm.isRunning)
                .help("\(desc.detail). Explicit --category \(desc.id) plus --include-global-caches are both required.")
            }

            Toggle(isOn: Binding(
                get: { vm.scanPreferences.trashEnabled },
                set: { vm.setTrashEnabled($0) })) {
                HStack(spacing: 4) {
                    Text("Trash (explicit opt-in, off by default)").font(.caption)
                    Text("trash").font(.caption2).monospaced().foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)
            .disabled(vm.isRunning)
            .help("Trash is never default-on. Requires --category trash and an explicit --older-than N (> 0) age rule.")

            HStack(spacing: 6) {
                Text("Trash age rule (--older-than days, > 0 required):")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                TextField("> 0", text: Binding(
                    get: { vm.trashAgeText },
                    set: { vm.setTrashAgeText($0) }))
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .frame(width: 56)
                    .disabled(vm.isRunning)
            }
            if let validation = vm.scanValidationError {
                Text(validation)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - full category catalog (labels, ids, opt-in state, sizes/counts)

    private var categoryCatalogSection: some View {
        let usages = scourCategoryUsages(result: vm.scanResult)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Categories")
                    .font(.subheadline).bold()
                Spacer()
                Text("\(CategoryCatalog.all.count) known ids · engine decides verdicts")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            ForEach(CategoryDisplayGroup.allCases) { group in
                let groupUsages = usages.filter { $0.descriptor.group == group }
                if !groupUsages.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(group.title)
                            .font(.caption2).bold()
                            .foregroundStyle(.secondary)
                        ForEach(groupUsages) { usage in
                            categoryUsageRow(usage)
                        }
                    }
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private func categoryUsageRow(_ usage: CategoryUsage) -> some View {
        let d = usage.descriptor
        return HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(d.label).font(.caption)
                HStack(spacing: 4) {
                    Text(d.id)
                        .font(.caption2).monospaced()
                        .foregroundStyle(.secondary)
                    if d.requiresExplicitCategory {
                        tagBadge("opt-in", tint: .blue)
                    }
                    if d.isGlobalScope {
                        tagBadge("global", tint: .secondary)
                    }
                    if d.requiresExplicitAgeRule {
                        tagBadge("age > 0", tint: .orange)
                    }
                    if d.isReportOnly {
                        tagBadge("report-only", tint: .purple)
                    }
                }
                Text(categoryOptInStateText(d))
                    .font(.caption2)
                    .foregroundStyle(d.isReportOnly ? Color.purple : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                if usage.hasScanData {
                    Text("\(usage.itemCount) items")
                        .font(.caption2).bold()
                    Text(ScourFormat.bytes(usage.bytes))
                        .font(.caption2).foregroundStyle(.secondary)
                    if usage.safeItemCount > 0 {
                        Text("\(usage.safeItemCount) safe · \(ScourFormat.bytes(usage.safeBytes))")
                            .font(.caption2).foregroundStyle(.green)
                    }
                } else {
                    Text("—")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .help(d.detail)
    }

    private func categoryOptInStateText(_ d: CategoryDescriptor) -> String {
        if d.isReportOnly {
            return "Report-only — visible for totals, never selectable or deleted"
        }
        if d.requiresExplicitAgeRule {
            if vm.scanPreferences.trashEnabled {
                if let days = vm.scanPreferences.trashAgeDays, days > 0 {
                    return "Explicit opt-in on with age rule \(days)d (--category trash --older-than \(days))"
                }
                return "Opt-in on but blocked: enter a positive age rule (> 0 days)"
            }
            return "Off by default — explicit --category trash plus --older-than N (> 0) required"
        }
        if d.requiresExplicitCategory {
            let on = vm.scanPreferences.enabledOptInCategories.contains(d.id)
            if !on {
                return "Opt-in off — requires explicit --category \(d.id)\(d.requiresGlobalCachesOptIn ? " + global caches opt-in" : "")"
            }
            if d.requiresGlobalCachesOptIn && !vm.scanPreferences.includeGlobalCaches {
                return "Category selected, but global scope opt-in is still off (double opt-in not met)"
            }
            return "Double opt-in met — --category \(d.id) + global scope enabled"
        }
        if d.requiresGlobalCachesOptIn {
            return vm.scanPreferences.includeGlobalCaches
                ? "Default category, global scope opt-in on"
                : "Default category, global scope opt-in off"
        }
        return "Default category (root scope)"
    }

    private func tagBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(tint)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
    }

    @ViewBuilder
    private func scanResults(_ result: ScanResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Latest scan")
                    .font(.subheadline).bold()
                Spacer()
                Text("\(result.summary.itemCount) items · \(ScourFormat.bytes(result.summary.totalBytes)) total · \(ScourFormat.bytes(result.summary.reclaimableBytes)) reclaimable")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(scourCategoryGroups(result.items)) { group in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(group.label).font(.caption).bold()
                            Text(group.category).font(.caption2).monospaced().foregroundStyle(.secondary)
                        }
                        if group.isReportOnly {
                            tagBadge("report-only", tint: .purple)
                        }
                        Spacer()
                        Text("\(group.items.count) items · \(ScourFormat.bytes(group.totalBytes))")
                            .font(.caption2).foregroundStyle(.secondary)
                        if !group.safeItems.isEmpty {
                            Text("\(group.safeItems.count) safe")
                                .font(.caption2).bold()
                                .foregroundStyle(.green)
                        }
                    }
                    if group.isReportOnly {
                        Text("Visible for reporting only — never selectable or deleted by scour.")
                            .font(.caption2)
                            .foregroundStyle(.purple)
                    }
                    ForEach(group.items) { item in
                        BrowseItemRow(item: item)
                    }
                }
            }
            if let errors = result.errors, !errors.isEmpty {
                DisclosureGroup("Scan errors (\(errors.count))") {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(errors.enumerated()), id: \.offset) { _, e in
                            Text("\(e.path): \(e.message)")
                                .font(.caption2)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func completionCard(_ completion: CompletionSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(completion.partial
                     ? "Clean stopped early — freed \(ScourFormat.bytes(completion.freedBytes)) so far"
                     : "Clean complete — freed \(ScourFormat.bytes(completion.freedBytes))")
                    .font(.subheadline).bold()
            }
            if !completion.deleted.isEmpty {
                Text("Deleted (\(completion.deleted.count))")
                    .font(.caption).bold()
                ForEach(completion.deleted) { item in
                    HStack {
                        Text(item.path).font(.caption2).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(ScourFormat.bytes(item.bytesFreed)).font(.caption2).foregroundStyle(.secondary)
                    }
                    .help(item.path)
                }
            }
            if !completion.failed.isEmpty {
                Text("Failed (\(completion.failed.count))")
                    .font(.caption).bold().foregroundStyle(.red)
                ForEach(completion.failed) { item in
                    Text("\(item.path) — \(item.reason ?? "failed")")
                        .font(.caption2).foregroundStyle(.red).lineLimit(2).help(item.path)
                }
            }
            if !completion.skipped.isEmpty {
                Text("Skipped / refused (\(completion.skipped.count))")
                    .font(.caption).bold().foregroundStyle(.orange)
                ForEach(completion.skipped) { item in
                    Text("\(item.path) — \(item.reason ?? "skipped")")
                        .font(.caption2).foregroundStyle(.orange).lineLimit(2).help(item.path)
                }
            }
            HStack {
                Text("Saved to audit history below.")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { vm.dismissCompletion() }
                    .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private var auditHistory: some View {
        if !vm.auditEntries.isEmpty {
            DisclosureGroup("Audit history (\(vm.auditEntries.count))") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(vm.auditEntries.reversed())) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(entry.timestamp) · freed \(ScourFormat.bytes(entry.freedBytes))\(entry.partial ? " · partial" : "")")
                                .font(.caption).bold()
                            Text("\(entry.deleted.count) deleted · \(entry.failed.count) failed · \(entry.skipped.count) skipped")
                                .font(.caption2).foregroundStyle(.secondary)
                            ForEach(entry.deleted) { item in
                                Text("deleted \(item.path) (\(ScourFormat.bytes(item.bytesFreed)))")
                                    .font(.caption2).lineLimit(1).truncationMode(.middle).help(item.path)
                            }
                            ForEach(entry.failed) { item in
                                Text("failed \(item.path) — \(item.reason ?? "")")
                                    .font(.caption2).foregroundStyle(.red).lineLimit(1).truncationMode(.middle).help(item.path)
                            }
                            ForEach(entry.skipped) { item in
                                Text("skipped \(item.path) — \(item.reason ?? "")")
                                    .font(.caption2).foregroundStyle(.orange).lineLimit(1).truncationMode(.middle).help(item.path)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var doctorSection: some View {
        if let doctor = vm.doctor {
            DisclosureGroup("Doctor") {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(doctor.checks) { check in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: doctorIcon(check.status))
                                .foregroundStyle(doctorTint(check.status))
                                .font(.caption2)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(check.name).font(.caption).bold()
                                Text(check.detail).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func doctorIcon(_ status: String) -> String {
        switch status {
        case "ok": return "checkmark.circle.fill"
        case "warn": return "exclamationmark.triangle.fill"
        case "fail": return "xmark.octagon.fill"
        default: return "circle.fill"
        }
    }

    private func doctorTint(_ status: String) -> Color {
        switch status {
        case "ok": return .green
        case "warn": return .orange
        case "fail": return .red
        default: return .secondary
        }
    }

    @ViewBuilder
    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Settings")
                .font(.caption).bold()
            HStack(spacing: 6) {
                TextField("Engine path override (empty = bundled/PATH)", text: $enginePathText)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                Button("Save") {
                    vm.setEngineOverride(enginePathText)
                    Task { await vm.refreshEngine() }
                }
                .controlSize(.small)
                .disabled(vm.isRunning)
            }
            if case .ready(let path) = vm.engineStatus {
                Text("Engine: \(path)")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            launchAtLoginRow
        }
    }

    @ViewBuilder
    private var launchAtLoginRow: some View {
        switch vm.launchState {
        case .unavailable(let reason):
            HStack(spacing: 6) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text("Launch at login unavailable: \(reason)")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        case .enabled, .disabled:
            Toggle("Launch at login", isOn: Binding(
                get: { LaunchAtLogin.isChecked(vm.launchState) },
                set: { vm.setLaunchAtLogin($0) }))
                .toggleStyle(.checkbox)
                .font(.caption)
        }
        if let message = vm.launchErrorMessage {
            Text(message).font(.caption2).foregroundStyle(.red)
        }
    }

    private var footerRow: some View {
        HStack {
            Text("The engine decides; this app only renders and confirms.")
                .font(.caption2).foregroundStyle(.secondary)
            Spacer()
            Button("Quit Scour") {
                NSApp.terminate(nil)
            }
            .controlSize(.small)
        }
    }
}

private struct BrowseItemRow: View {
    var item: ScanItem

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: iconName)
                .foregroundStyle(iconTint)
                .font(.caption)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.displayPath)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(item.reason)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                badges
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(ScourFormat.bytes(item.bytes)).font(.caption).bold()
                Text(ScourFormat.age(days: item.ageDays))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .help(item.path)
    }

    private var iconName: String {
        if item.isReportOnly { return "eye.fill" }
        if item.isProtected { return "shield.fill" }
        if item.safe { return "checkmark.circle.fill" }
        return "lock.fill"
    }

    private var iconTint: Color {
        if item.isReportOnly { return .purple }
        if item.isProtected { return .orange }
        if item.safe { return .green }
        return .secondary
    }

    @ViewBuilder
    private var badges: some View {
        HStack(spacing: 4) {
            if item.isReportOnly {
                badge("Report-only")
            }
            if item.isProtected {
                badge("Protected")
            }
            if item.pruneOnly == true {
                badge("Prune-only")
            }
            if let containedBy = item.containedBy {
                badge("in \(containedBy)")
            }
            if let browser = item.browser {
                badge(browser)
            }
            if item.browserRunning == true {
                badge("browser running")
            }
            if let installerType = item.installerType {
                badge(".\(installerType)")
            }
            if let simulator = item.simulator {
                badge(simulator.stateKnown == true ? (simulator.state ?? "state unknown") : "state unknown")
            }
            if let deviceName = item.deviceName {
                badge(deviceName)
            }
            if item.category == "orphan-leftover" {
                if let owner = item.ownerAppName {
                    badge("owner: \(owner)")
                }
                if let basis = item.matchBasis {
                    badge(basis)
                }
            }
            if item.scope == "global" {
                badge("global")
            }
            if let deleted = item.deleted {
                badge(deleted ? "deleted" : "not deleted")
            }
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
    }
}
