import Foundation

/// Pure selection state for the S4 preview. The engine remains the
/// authority on safety: only items the engine marked `safe: true` in
/// its dry-run result are selectable here; everything else is rendered
/// locked. Checking a category checks its currently-safe items.
/// Starts empty (nothing checked by default).
struct PreviewSelection {
    let items: [ScanItem]
    private(set) var selectedPaths: Set<String> = []

    init(items: [ScanItem]) {
        self.items = items
    }

    static func isSelectable(_ item: ScanItem) -> Bool {
        item.safe && item.deleted != true && !item.isReportOnly
    }

    func isSelectable(path: String) -> Bool {
        guard let item = items.first(where: { $0.path == path }) else { return false }
        return Self.isSelectable(item)
    }

    func isSelected(path: String) -> Bool {
        selectedPaths.contains(path) && isSelectable(path: path)
    }

    mutating func toggleItem(path: String) {
        guard isSelectable(path: path) else { return }
        if selectedPaths.contains(path) {
            selectedPaths.remove(path)
        } else {
            selectedPaths.insert(path)
        }
    }

    func selectableItems(inCategory category: String) -> [ScanItem] {
        items.filter { $0.category == category && Self.isSelectable($0) }
    }

    func isCategoryChecked(_ category: String) -> Bool {
        let selectable = selectableItems(inCategory: category)
        guard !selectable.isEmpty else { return false }
        return selectable.allSatisfy { selectedPaths.contains($0.path) }
    }

    mutating func setCategory(_ category: String, checked: Bool) {
        for item in selectableItems(inCategory: category) {
            if checked {
                selectedPaths.insert(item.path)
            } else {
                selectedPaths.remove(item.path)
            }
        }
    }

    /// Selected items, defensively re-filtered to currently selectable.
    var selectedItems: [ScanItem] {
        items.filter { selectedPaths.contains($0.path) && Self.isSelectable($0) }
    }

    var selectedCount: Int { selectedItems.count }

    /// Byte total the way the engine accounts freed bytes: a contained
    /// item counts only when its ancestor is not also selected (else
    /// its bytes are already inside the ancestor's). Unsafe ancestors
    /// make contained items unsafe in the engine result (#14), so they
    /// arrive here locked and unselectable.
    var countedBytes: UInt64 {
        ScanSummary.countedBytes(of: selectedItems)
    }

    /// Gross sum including contained items (display only).
    var grossBytes: UInt64 {
        selectedItems.reduce(UInt64(0)) { $0 + $1.bytes }
    }

    var sortedSelectedPaths: [String] {
        selectedItems.map(\.path).sorted()
    }
}
