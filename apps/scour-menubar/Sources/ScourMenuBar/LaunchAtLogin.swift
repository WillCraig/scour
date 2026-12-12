import Foundation
import ServiceManagement

enum LaunchAtLoginState: Equatable {
    case enabled
    case disabled
    /// Not running from an installed app bundle (e.g. `swift run` in a
    /// build directory): SMAppService cannot register. Manual launch
    /// still works; the toggle explains itself instead of failing mute.
    case unavailable(String)
}

/// Thin wrapper over SMAppService.mainApp (macOS 13+). No daemon or
/// helper beyond the app itself.
struct LaunchAtLogin {
    /// Pure mapping from SMAppService status (unit-testable without
    /// touching the real login-item registry).
    static func state(from status: SMAppService.Status) -> LaunchAtLoginState {
        if status == .enabled || status == .requiresApproval {
            return .enabled
        }
        if status == .notRegistered {
            return .disabled
        }
        return .unavailable("App bundle not found by SMAppService; install the built .app to use launch-at-login.")
    }

    static func current() -> LaunchAtLoginState {
        state(from: SMAppService.mainApp.status)
    }

    static func isChecked(_ state: LaunchAtLoginState) -> Bool {
        state == .enabled
    }

    /// Returns the resulting state, or throws with a displayable
    /// message. Registration requires a real app bundle + signing;
    /// failures are surfaced, never swallowed.
    @discardableResult
    static func setEnabled(_ on: Bool) throws -> LaunchAtLoginState {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            throw LaunchAtLoginError.message("Could not \(on ? "enable" : "disable") launch-at-login: \(error.localizedDescription)")
        }
        return current()
    }
}

enum LaunchAtLoginError: Error {
    case message(String)
}
