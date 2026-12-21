import SwiftUI

/// Menu bar app entry (S3 decision D3: `MenuBarExtra` with the window
/// panel style — native positioning, accessibility, and Dark Mode for
/// free, minimum macOS 13 like the engine package). The label reflects
/// disk-free + last-scan reclaimable and the idle/scanning/cleaning/
/// attention state.
@main
struct ScourMenuBarApp: App {
    @StateObject private var viewModel: ScourViewModel

    init() {
        let vm = ScourViewModel()
        _viewModel = StateObject(wrappedValue: vm)
        // Bootstrap at launch, not only when the panel first opens
        // (PanelView.task): otherwise the status item never leaves
        // the placeholder "Scour" label, the persisted last-scan
        // total is never loaded, and no engine/doctor check runs
        // until first click. (A .task on the MenuBarExtra label
        // does not run — labels are rendered snapshots.)
        Task { @MainActor in await vm.bootstrap() }
    }

    var body: some Scene {
        MenuBarExtra {
            PanelView()
                .environmentObject(viewModel)
        } label: {
            Label(viewModel.statusTitle, systemImage: viewModel.statusIconName)
        }
        .menuBarExtraStyle(.window)
    }
}
