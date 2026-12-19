import Foundation

/// Fixture-only environment overrides (`SCOUR_SIMCTL`, `SCOUR_PS`,
/// `SCOUR_FAKE_RUNNING_APPS`, `SCOUR_TEST_APP_DIRS`,
/// `SCOUR_FAKE_RUNNING_BROWSERS`, `SCOUR_TMUTIL`, ...).
///
/// These are compiled into the binary only when it is built for contract
/// tests with `-Xswiftc -DSCOUR_TEST_SEAMS`. Production release builds
/// ignore them, so an inherited environment variable can never disable a
/// safety check (for example pointing `SCOUR_PS` at a helper that prints
/// nothing, or making a running browser look idle).
enum TestSeams {
    static func env(_ name: String) -> String? {
        #if SCOUR_TEST_SEAMS
        return ProcessInfo.processInfo.environment[name]
        #else
        _ = name
        return nil
        #endif
    }
}
