import Foundation

/// Shared process/argv matching for running-app refusal.
///
/// The historical library-caches check matched the cache directory basename
/// and its tokens against the process command line (`ps -axo pid=,ppid=,command=`).
/// That misses bundle-id-shaped
/// caches whose owning process has a different name (e.g.
/// `com.apple.DeveloperTools` vs `Xcode.app/Contents/MacOS/Xcode`, or
/// `JetBrains` vs `IntelliJ IDEA.app/.../idea`). This catalog adds an
/// enumerated mapping from known bundle ids / cache directory names to real
/// macOS process names and command-line tokens. Unknown names keep the
/// existing basename/token check unchanged.
///
/// Process tokens are lowercased and matched at alphanumeric boundaries so
/// short names (e.g. `Xcode` doesn't match `xcodegen`) stay useful while
/// still failing closed in the false-positive direction. Mappings were
/// verified against `ps -axo command=`, installed app `Info.plist`
/// (`CFBundleIdentifier`/`CFBundleExecutable`), and common macOS process
/// layouts on 2026-12-19.
enum RunningAppMapping {
    fileprivate static let xcodeTokens = [
        "xcode", "xcodebuild", "xcbbuildservice", "swbbuildservice",
        "sourcekitservice", "swift-frontend", "swiftc", "swift-build",
        "swiftpm", "mcpbridge", "xctest", "debugserver",
    ]
    fileprivate static let safariTokens = [
        "safari", "webkit", "webcontent", "safariviewservice", "safebrowsing",
    ]
    fileprivate static let chromeTokens = [
        "google chrome", "chrome", "chromium", "chrome helper",
        "chrome_crashpad", "googleupdater", "google software update",
    ]
    fileprivate static let firefoxTokens = [
        "firefox", "firefoxdeveloperedition", "firefox nightly", "plugin-container",
    ]
    fileprivate static let dockerTokens = [
        "docker", "docker desktop", "com.docker.", "vpnkit", "dockerd",
    ]
    fileprivate static let jetbrainsTokens = [
        "jetbrains", "intellij", "idea", "pycharm", "webstorm", "goland",
        "clion", "rider", "rubymine", "phpstorm", "datagrip",
        "android studio", "fleet", "fsnotifier", "jcef_helper",
    ]
    fileprivate static let toolboxTokens = [
        "jetbrains toolbox", "jetbrains-toolbox", "jetbrains", "toolbox",
    ]
    fileprivate static let simulatorTokens = [
        "simulator", "simulatortrampoline", "coresimulator",
        "coresimulatorservice", "launchd_sim", "simctl",
    ]
    fileprivate static let vscodeTokens = [
        "visual studio code", "code helper", "vscode", "code - insiders",
    ]
    fileprivate static let slackTokens = ["slack", "slack helper"]
    fileprivate static let arcTokens = ["arc", "arc helper"]

    /// Exact lowercased bundle-id / cache-directory-name mappings.
    static let knownMappings: [String: [String]] = [
        // Xcode / DeveloperTools (the Dec 19 canary hole)
        "com.apple.developertools": xcodeTokens,
        "com.apple.dt.xcode": xcodeTokens,
        "com.apple.dt.xcode.itunessoftwareservice": xcodeTokens,
        "com.apple.dt.xcodebuild": xcodeTokens,
        "com.apple.dt.xctest.tool": xcodeTokens,
        "com.apple.dt.mcp-server": xcodeTokens,
        "com.apple.dt.mcpbridge": xcodeTokens,

        // Browsers / WebKit
        "com.apple.safari": safariTokens,
        "com.apple.safari.safebrowsing": safariTokens,
        "com.apple.webkit": safariTokens,
        "com.google.chrome": chromeTokens,
        "com.google.chrome.canary": chromeTokens,
        "com.google.chrome.beta": chromeTokens,
        "com.google.chrome.dev": chromeTokens,
        "com.google.chromium": chromeTokens,
        "org.chromium.chromium": chromeTokens,
        "com.brave.browser": ["brave browser", "brave"],
        "com.microsoft.edgemac": ["microsoft edge", "edge helper", "msedge"],
        "com.vivaldi.vivaldi": ["vivaldi"],
        "com.operasoftware.opera": ["opera"],
        "company.thebrowser.browser": arcTokens,
        "com.google.googleupdater": ["googleupdater", "google software update"],
        "org.mozilla.firefox": firefoxTokens,
        "org.mozilla.firefoxdeveloperedition": firefoxTokens,
        "org.mozilla.nightly": firefoxTokens,
        "firefox": firefoxTokens,

        // Docker Desktop and daemon helpers
        "com.docker.docker": dockerTokens,
        "docker desktop": dockerTokens,
        "docker-secrets-engine": dockerTokens,

        // JetBrains IDEs / Toolbox
        "jetbrains": jetbrainsTokens,
        "com.jetbrains.toolbox": toolboxTokens,

        // Simulator / CoreSimulator
        "com.apple.coresimulator": simulatorTokens,
        "com.apple.iphonesimulator": simulatorTokens,
        "coresimulator": simulatorTokens,
        "simulator": simulatorTokens,

        // VS Code / common Electron apps (verified bundle ids/executables)
        "com.microsoft.vscode": vscodeTokens,
        "com.microsoft.vscodeinsiders": vscodeTokens,
        "com.todesktop.230313mzl4w4u92": ["cursor", "cursor helper"],
        "cursor-compile-cache": ["cursor", "cursor helper"],
        "com.tinyspeck.slackmacgap": slackTokens,
        "com.anthropic.claudefordesktop": ["claude", "claude helper"],
        "com.t3tools.t3code": ["t3 code", "t3 code (nightly)", "t3code"],
        "com.electron.ollama": ["ollama", "ollama helper"],
        "ai.opencode.desktop": ["opencode"],
        "com.openai.codex": ["chatgpt"],
        "com.anysphere.sand": ["grok bot", "grok bot helper"],
    ]

    /// Enumerated bundle-id families that share an owner process set.
    /// Exact keys above take precedence.
    static let familyPrefixes: [(prefix: String, tokens: [String])] = [
        ("com.apple.developertools.", xcodeTokens),
        ("com.apple.dt.xcode.", xcodeTokens),
        ("com.apple.dt.", xcodeTokens),
        ("com.apple.safari.", safariTokens),
        ("com.apple.webkit.", safariTokens),
        ("com.google.chrome.", chromeTokens),
        ("org.mozilla.firefox", firefoxTokens),
        ("com.jetbrains.", jetbrainsTokens),
        ("com.apple.coresimulator.", simulatorTokens),
        ("com.docker.", dockerTokens),
    ]

    static func ownerTokens(forName name: String) -> [String] {
        let lower = name.lowercased()
        if let exact = knownMappings[lower] { return exact }
        for family in familyPrefixes where lower.hasPrefix(family.prefix) {
            return family.tokens
        }
        return []
    }

    /// True when `token` occurs in `line` (already lowercased) with
    /// alphanumeric boundaries at its alphanumeric ends.
    static func lineContainsToken(_ line: String, _ token: String) -> Bool {
        guard let first = token.first, let last = token.last else { return false }
        let requireBefore = first.isLetter || first.isNumber
        let requireAfter = last.isLetter || last.isNumber
        var searchStart = line.startIndex
        while searchStart < line.endIndex,
              let range = line.range(of: token, range: searchStart..<line.endIndex) {
            var ok = true
            if requireBefore, range.lowerBound != line.startIndex {
                let prev = line[line.index(before: range.lowerBound)]
                if prev.isLetter || prev.isNumber { ok = false }
            }
            if requireAfter, range.upperBound != line.endIndex {
                let next = line[range.upperBound]
                if next.isLetter || next.isNumber { ok = false }
            }
            if ok { return true }
            searchStart = line.index(after: range.lowerBound)
        }
        return false
    }
}
