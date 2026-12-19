import SwiftUI

/// S4 preview sheet: per-category checkboxes (unchecked by default),
/// unsafe items visible but locked with the engine's reason. Nothing
/// here can delete — Review only asks the engine for a dry-run of the
/// exact selection, then Confirm is the only path to --apply.
struct PreviewView: View {
    @EnvironmentObject var vm: ScourViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "trash")
                Text("Preview cleanup")
                    .font(.headline)
                Spacer()
                if vm.phase == .scanning {
                    ProgressView().controlSize(.small)
                }
            }
            Text("Dry-run just evaluated by the engine. Categories start unchecked — check what to include. Unsafe items are locked with the engine's reason; protected paths stay protected.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if vm.previewRefusedCount > 0 {
                Text("\(vm.previewRefusedCount) item(s) that were safe at scan time are now locked by the engine's fresh dry-run.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if let error = vm.sheetErrorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let preview = vm.preview {
                        ForEach(scourCategoryGroups(preview.items)) { group in
                            categorySection(group, preview: preview)
                        }
                    } else {
                        Text("No preview available.")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(vm.preview?.selectedCount ?? 0) items selected")
                        .font(.subheadline).bold()
                    Text(previewBytesText)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") {
                    vm.cancelPreview()
                }
                Button("Review selection…") {
                    Task { await vm.confirmSelection() }
                }
                .disabled((vm.preview?.selectedCount ?? 0) == 0 || vm.phase != .idle)
                .help("Ask the engine to dry-run exactly this selection")
            }
        }
        .padding(16)
        .frame(minWidth: 480, minHeight: 540)
        .sheet(isPresented: $vm.showConfirm) {
            ConfirmView()
        }
    }

    private var previewBytesText: String {
        guard let preview = vm.preview else { return "0 B" }
        var text = "\(ScourFormat.bytes(preview.countedBytes)) counted"
        if preview.grossBytes != preview.countedBytes {
            text += " (\(ScourFormat.bytes(preview.grossBytes)) including contained)"
        }
        return text
    }

    @ViewBuilder
    private func categorySection(_ group: CategoryGroup, preview: PreviewSelection) -> some View {
        let selectable = preview.selectableItems(inCategory: group.category)
        let reportOnly = group.isReportOnly
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if reportOnly {
                    Image(systemName: "eye.fill")
                        .foregroundStyle(.purple)
                        .font(.caption)
                        .frame(width: 16)
                } else {
                    Toggle("", isOn: Binding(
                        get: { preview.isCategoryChecked(group.category) },
                        set: { vm.previewSetCategory(group.category, checked: $0) }))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .disabled(selectable.isEmpty)
                        .help(selectable.isEmpty ? "No safe items in this category" : "Select all safe items in \(group.label)")
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(group.label).font(.subheadline).bold()
                    Text(group.category).font(.caption2).monospaced().foregroundStyle(.secondary)
                }
                if reportOnly {
                    Text("Report-only")
                        .font(.caption2).bold().foregroundStyle(.purple)
                }
                Spacer()
                if reportOnly {
                    Text("\(group.items.count) items · \(ScourFormat.bytes(group.totalBytes)) · never deletable")
                        .font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text("\(selectable.filter { preview.isSelected(path: $0.path) }.count)/\(selectable.count) safe selected · \(ScourFormat.bytes(group.totalBytes))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            if reportOnly {
                Text("Report-only category: shown for reporting only, never selectable and never deleted.")
                    .font(.caption2).foregroundStyle(.purple)
            }
            ForEach(group.items) { item in
                if PreviewSelection.isSelectable(item) {
                    HStack(alignment: .top, spacing: 6) {
                        Toggle("", isOn: Binding(
                            get: { preview.isSelected(path: item.path) },
                            set: { _ in vm.previewToggleItem(path: item.path) }))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                        itemLabels(item)
                        Spacer(minLength: 8)
                        Text(ScourFormat.bytes(item.bytes)).font(.caption)
                    }
                    .help(item.path)
                } else {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: item.isReportOnly ? "eye.fill" : (item.isProtected ? "shield.fill" : "lock.fill"))
                            .foregroundStyle(item.isReportOnly ? .purple : (item.isProtected ? .orange : .secondary))
                            .font(.caption)
                            .frame(width: 16)
                        itemLabels(item)
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(item.isReportOnly ? "Report-only" : "Locked")
                                .font(.caption2).bold()
                                .foregroundStyle(item.isReportOnly ? .purple : .orange)
                            Text(ScourFormat.bytes(item.bytes)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .help(item.path)
                }
            }
        }
    }

    private func itemLabels(_ item: ScanItem) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(item.displayPath)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(item.reason)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if let containedBy = item.containedBy {
                Text("contained in \(containedBy) — its bytes count through the parent")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// S4 confirm sheet: exactly what will be deleted (the engine's dry-run
/// intended set for the selection), item count, paths, byte total.
/// Cancel here deletes nothing; there is no other route to --apply.
struct ConfirmView: View {
    @EnvironmentObject var vm: ScourViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "trash.fill").foregroundStyle(.red)
                Text("Delete these items?")
                    .font(.headline)
            }
            if let model = vm.confirmModel {
                Text("The engine will delete exactly these \(model.items.count) items (\(ScourFormat.bytes(model.countedBytes)) counted). This cannot be undone. Safety guards are re-checked immediately before each deletion.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.items) { item in
                            HStack(alignment: .top, spacing: 6) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.displayPath)
                                        .font(.caption)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(item.path)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    if item.containedBy != nil {
                                        Text("contained — deleted with its parent")
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 8)
                                Text(ScourFormat.bytes(item.bytes)).font(.caption)
                            }
                        }
                    }
                }

                HStack {
                    Text("Total")
                        .font(.subheadline).bold()
                    Spacer()
                    Text(ScourFormat.bytes(model.countedBytes))
                        .font(.headline)
                }
                if model.grossBytes != model.countedBytes {
                    Text("Including contained items: \(ScourFormat.bytes(model.grossBytes)) gross (contained bytes are counted through their parent, once).")
                        .font(.caption2).foregroundStyle(.secondary)
                }

                HStack {
                    Spacer()
                    Button("Cancel") {
                        vm.cancelConfirm()
                    }
                    Button(role: .destructive) {
                        Task { await vm.confirmClean() }
                    } label: {
                        Label("Delete \(model.items.count) items (\(ScourFormat.bytes(model.countedBytes)))", systemImage: "trash")
                    }
                    .keyboardShortcut(.defaultAction)
                }
            } else {
                Text("Nothing to confirm.")
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("OK") { vm.cancelConfirm() }
                }
            }
        }
        .padding(16)
        .frame(minWidth: 440, minHeight: 420)
    }
}
