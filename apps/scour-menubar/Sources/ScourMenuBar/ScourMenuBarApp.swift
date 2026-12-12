import SwiftUI

/// Menu bar app entry (S3 decision D3: `MenuBarExtra` with the window
/// panel style — native positioning, accessibility, and Dark Mode for
/// free, minimum macOS 13 like the engine package). The label reflects
/// disk-free + last-scan reclaimable and the idle/scanning/cleaning/
/// attention state.
@main
struct ScourMenuBarApp: App {
    @StateObject private var viewModel = ScourViewModel()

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
