import Darwin
import Foundation

/// Issue #9: `scour status` — read-only system/disk pressure readout.
/// No daemon, no polling, no notifications, no mutation of any kind, no sudo.
/// Top pressure sources reuse the scan engine (`collectItems` in main.swift,
/// which uses the existing Discovery + WalkerBridge) with a short time budget
/// so status does not turn into a full crawl.

final class DeadlineState: @unchecked Sendable {
    var hit = false
}

struct StatusVolume {
    var mount: String
    var name: String
    var totalBytes: UInt64
    var freeBytes: UInt64
    var usedBytes: UInt64
    var usedPercent: Int
}

struct StatusMemory {
    var totalBytes: UInt64
    var usedBytes: UInt64
    var freeBytes: UInt64
    var activeBytes: UInt64
    var inactiveBytes: UInt64
    var wiredBytes: UInt64
    var compressedBytes: UInt64
    var pressure: String
}

struct StatusCPU {
    var loadAverages: [Double]
    var logicalCores: Int
}

struct StatusBattery {
    var percentage: Int
    var charging: Bool
    var state: String
}

struct StatusThermal {
    var state: String
}

struct StatusTopSource {
    var path: String
    var category: String
    var bytes: UInt64
    var ageDays: Int
    var safe: Bool
}

struct StatusTopSources {
    var largest: [StatusTopSource]
    var oldest: [StatusTopSource]
    var budgetMs: Int
    var truncated: Bool
}

struct StatusReport {
    var volumes: [StatusVolume]
    var memory: StatusMemory
    var cpu: StatusCPU
    var battery: StatusBattery?
    var thermal: StatusThermal?
    var topSources: StatusTopSources
    var errors: [ScourErrorEntry]
}

enum StatusCollector {
    static let topSourceBudgetMs = 400
    static let topSourceLimit = 5

    // MARK: - volumes

    static func collectVolumes() -> [StatusVolume] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeIsLocalKey,
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: []) else {
            return []
        }
        var result: [StatusVolume] = []
        var seen = Set<String>()
        for url in urls {
            let mount = ScourPaths.normalize(url.path)
            // User-visible local volumes only: the boot volume and /Volumes/*.
            guard mount == "/" || mount.hasPrefix("/Volumes/") else { continue }
            guard seen.insert(mount).inserted else { continue }
            guard let rv = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            guard rv.volumeIsLocal == true else { continue }
            guard let total = rv.volumeTotalCapacity, total > 0 else { continue }
            let avail = max(0, rv.volumeAvailableCapacity ?? 0)
            let free = min(total, avail)
            let used = total - free
            let pct = total > 0 ? Int((Double(used) / Double(total) * 100.0).rounded()) : 0
            result.append(StatusVolume(
                mount: mount,
                name: rv.volumeName ?? mount,
                totalBytes: UInt64(total),
                freeBytes: UInt64(free),
                usedBytes: UInt64(used),
                usedPercent: pct
            ))
        }
        result.sort {
            if ($0.mount == "/") != ($1.mount == "/") { return $0.mount == "/" }
            return Array($0.mount.utf8).lexicographicallyPrecedes(Array($1.mount.utf8))
        }
        return result
    }

    // MARK: - memory

    static func collectMemory() -> StatusMemory {
        let total = ProcessInfo.processInfo.physicalMemory
        var free: UInt64 = 0
        var active: UInt64 = 0
        var inactive: UInt64 = 0
        var wired: UInt64 = 0
        var compressed: UInt64 = 0
        let host = mach_host_self()
        var pageSize: vm_size_t = 0
        if host_page_size(host, &pageSize) == KERN_SUCCESS {
            var vmStats = vm_statistics64_data_t()
            var count = mach_msg_type_number_t(
                MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
            let kr = withUnsafeMutablePointer(to: &vmStats) { ptr -> kern_return_t in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                    host_statistics64(host, HOST_VM_INFO64, intPtr, &count)
                }
            }
            if kr == KERN_SUCCESS {
                let ps = UInt64(pageSize)
                free = UInt64(vmStats.free_count) * ps
                active = UInt64(vmStats.active_count) * ps
                inactive = UInt64(vmStats.inactive_count) * ps
                wired = UInt64(vmStats.wire_count) * ps
                compressed = UInt64(vmStats.compressor_page_count) * ps
            }
        }
        let used = active + wired + compressed
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        var pressure = "unknown"
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            switch level {
            case 1: pressure = "normal"
            case 2: pressure = "warning"
            case 4: pressure = "critical"
            default: pressure = "unknown"
            }
        }
        return StatusMemory(
            totalBytes: total,
            usedBytes: used,
            freeBytes: free,
            activeBytes: active,
            inactiveBytes: inactive,
            wiredBytes: wired,
            compressedBytes: compressed,
            pressure: pressure
        )
    }

    // MARK: - cpu

    static func collectCPU() -> StatusCPU {
        var loads = [Double](repeating: 0.0, count: 3)
        let n = loads.withUnsafeMutableBufferPointer { buf -> Int32 in
            guard let base = buf.baseAddress else { return 0 }
            return getloadavg(base, 3)
        }
        if n < 3 {
            for idx in 0..<3 where idx >= Int(max(0, n)) { loads[idx] = 0.0 }
        }
        var cores: Int32 = 0
        var coresSize = MemoryLayout<Int32>.size
        var logical = ProcessInfo.processInfo.activeProcessorCount
        if sysctlbyname("hw.logicalcpu", &cores, &coresSize, nil, 0) == 0, cores > 0 {
            logical = Int(cores)
        }
        return StatusCPU(loadAverages: loads, logicalCores: max(1, logical))
    }

    // MARK: - battery (absent on desktops / when pmset has no battery)

    static func collectBattery() -> StatusBattery? {
        let pmset = "/usr/bin/pmset"
        guard FileManager.default.isExecutableFile(atPath: pmset) else { return nil }
        let r = GitRunner.run(executable: pmset, args: ["-g", "batt"], timeoutSeconds: 2)
        guard r.exitCode == 0, !r.timedOut else { return nil }
        let out = r.stdout
        if out.lowercased().contains("no batteries") { return nil }
        guard let regex = try? NSRegularExpression(pattern: "([0-9]{1,3})%") else { return nil }
        for line in out.components(separatedBy: "\n") {
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let m = regex.firstMatch(in: line, range: range), m.numberOfRanges >= 2,
                  let rRange = Range(m.range(at: 1), in: line),
                  let pct = Int(line[rRange]), pct >= 0, pct <= 100 else { continue }
            let lower = line.lowercased()
            var state = "unknown"
            var charging = false
            if lower.contains("discharging") {
                state = "discharging"
            } else if lower.contains("finishing charge") {
                state = "charging"
                charging = true
            } else if lower.contains("charging") {
                state = "charging"
                charging = true
            } else if lower.contains("charged") {
                state = "charged"
            } else if lower.contains("ac attached") {
                state = "ac-attached"
            }
            return StatusBattery(percentage: pct, charging: charging, state: state)
        }
        return nil
    }

    // MARK: - thermal (only when the OS/API exposes it; never faked)

    static func collectThermal() -> StatusThermal? {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return StatusThermal(state: "nominal")
        case .fair: return StatusThermal(state: "fair")
        case .serious: return StatusThermal(state: "serious")
        case .critical: return StatusThermal(state: "critical")
        @unknown default: return nil
        }
    }

    // MARK: - top pressure sources (reuse scan engine, bounded budget)

    static func collectTopSources(config: ScourConfig, git: String?) -> (StatusTopSources, [ScourErrorEntry]) {
        let roots = config.roots
        let enabled = Category.defaultOrder.filter { !config.disabledCategories.contains($0.rawValue) }
        var errors: [ScourErrorEntry] = []
        var excluded: [ExcludedPath] = []
        let opts = Options()
        let reporter = ProgressReporter(enabled: false, command: "scan", mode: "report")
        let deadlineState = DeadlineState()
        let deadline = Date().addingTimeInterval(Double(topSourceBudgetMs) / 1000.0)
        let items = collectItems(
            opts: opts, config: config, roots: roots, enabled: enabled,
            includeGlobal: config.includeGlobalCaches, freshBuildDays: config.freshBuildDays,
            git: git, errors: &errors, excluded: &excluded, reporter: reporter,
            deadline: deadline, deadlineState: deadlineState
        )
        let candidates = items.filter { $0.containedBy == nil }
        let largestItems = candidates.sorted { a, b in
            if a.bytes != b.bytes { return a.bytes > b.bytes }
            return byteOrderLess(a.path, b.path)
        }.prefix(topSourceLimit)
        let oldestItems = candidates.filter { $0.ageDays >= 0 }.sorted { a, b in
            if a.ageDays != b.ageDays { return a.ageDays > b.ageDays }
            if a.bytes != b.bytes { return a.bytes > b.bytes }
            return byteOrderLess(a.path, b.path)
        }.prefix(topSourceLimit)
        func convert(_ item: Item) -> StatusTopSource {
            StatusTopSource(
                path: item.path, category: item.category.rawValue,
                bytes: item.bytes, ageDays: item.ageDays, safe: item.safe
            )
        }
        let top = StatusTopSources(
            largest: largestItems.map(convert),
            oldest: oldestItems.map(convert),
            budgetMs: topSourceBudgetMs,
            truncated: deadlineState.hit
        )
        return (top, errors)
    }

    static func collect(config: ScourConfig, git: String?) -> StatusReport {
        let volumes = collectVolumes()
        let memory = collectMemory()
        let cpu = collectCPU()
        let battery = collectBattery()
        let thermal = collectThermal()
        let (top, errors) = collectTopSources(config: config, git: git)
        return StatusReport(
            volumes: volumes, memory: memory, cpu: cpu, battery: battery,
            thermal: thermal, topSources: top, errors: errors
        )
    }
}

// MARK: - output

private func formatDouble(_ d: Double) -> String {
    var s = String(format: "%.2f", d)
    while s.hasSuffix("0") { s.removeLast() }
    if s.hasSuffix(".") { s.removeLast() }
    return s
}

private func humanGiB(_ bytes: UInt64) -> String {
    String(format: "%.2f GiB", Double(bytes) / 1_073_741_824.0)
}

private func jsonTopSources(_ top: StatusTopSources) -> String {
    func jsonList(_ list: [StatusTopSource]) -> String {
        let parts = list.map { s in
            "{\"path\": \(JSONOut.escape(s.path)), \"category\": \(JSONOut.escape(s.category)), \"bytes\": \(s.bytes), \"age_days\": \(s.ageDays), \"safe\": \(s.safe)}"
        }
        return "[" + parts.joined(separator: ", ") + "]"
    }
    return "  \"top_pressure_sources\": {\n" +
        "    \"budget_ms\": \(top.budgetMs),\n" +
        "    \"truncated\": \(top.truncated),\n" +
        "    \"largest\": \(jsonList(top.largest)),\n" +
        "    \"oldest\": \(jsonList(top.oldest))\n" +
        "  },"
}

func statusJSON(_ report: StatusReport) -> String {
    var lines: [String] = []
    lines.append("{")
    lines.append("  \"schema_version\": 1,")
    lines.append("  \"tool\": { \"name\": \"scour\", \"version\": \"0.1.0\", \"implementation\": \"swift-cpp\" },")
    lines.append("  \"command\": \"status\",")
    lines.append("  \"generated_at\": \(JSONOut.escape(JSONOut.nowRFC3339())),")
    // volumes
    let volParts = report.volumes.map { v -> String in
        "{\"mount\": \(JSONOut.escape(v.mount)), \"name\": \(JSONOut.escape(v.name)), \"total_bytes\": \(v.totalBytes), \"free_bytes\": \(v.freeBytes), \"used_bytes\": \(v.usedBytes), \"used_percent\": \(v.usedPercent)}"
    }
    lines.append("  \"volumes\": [\(volParts.joined(separator: ", "))],")
    // memory
    let m = report.memory
    lines.append("  \"memory\": { \"total_bytes\": \(m.totalBytes), \"used_bytes\": \(m.usedBytes), \"free_bytes\": \(m.freeBytes), \"active_bytes\": \(m.activeBytes), \"inactive_bytes\": \(m.inactiveBytes), \"wired_bytes\": \(m.wiredBytes), \"compressed_bytes\": \(m.compressedBytes), \"pressure\": \(JSONOut.escape(m.pressure)) },")
    // cpu
    let loads = report.cpu.loadAverages.map { formatDouble($0) }.joined(separator: ", ")
    lines.append("  \"cpu\": { \"load_averages\": [\(loads)], \"logical_cores\": \(report.cpu.logicalCores) },")
    // battery (omitted when absent, never faked)
    if let b = report.battery {
        lines.append("  \"battery\": { \"percentage\": \(b.percentage), \"charging\": \(b.charging), \"state\": \(JSONOut.escape(b.state)) },")
    }
    // thermal (omitted when OS/API does not expose it)
    if let t = report.thermal {
        lines.append("  \"thermal\": { \"state\": \(JSONOut.escape(t.state)) },")
    }
    lines.append(jsonTopSources(report.topSources))
    let errParts = report.errors.map { e in "{\"path\": \(JSONOut.escape(e.path)), \"message\": \(JSONOut.escape(e.message))}" }
    lines.append("  \"errors\": [\(errParts.joined(separator: ", "))]")
    lines.append("}")
    return lines.joined(separator: "\n")
}

func statusPlain(_ report: StatusReport) -> String {
    var lines: [String] = []
    lines.append("scour status")
    lines.append("== disk volumes ==")
    if report.volumes.isEmpty {
        lines.append("  (no local volume information available)")
    }
    for v in report.volumes {
        lines.append("  \(v.mount) [\(v.name)] \(humanGiB(v.freeBytes)) free of \(humanGiB(v.totalBytes)) — \(humanGiB(v.usedBytes)) used (\(v.usedPercent)%)")
    }
    let m = report.memory
    lines.append("== memory ==")
    lines.append("  pressure \(m.pressure) — total \(humanGiB(m.totalBytes)), used \(humanGiB(m.usedBytes)), free \(humanGiB(m.freeBytes)) (active \(humanGiB(m.activeBytes)), inactive \(humanGiB(m.inactiveBytes)), wired \(humanGiB(m.wiredBytes)), compressed \(humanGiB(m.compressedBytes)))")
    lines.append("== cpu ==")
    let loads = report.cpu.loadAverages.map { formatDouble($0) }
    let loadStr = loads.count >= 3 ? "\(loads[0]) / \(loads[1]) / \(loads[2])" : loads.joined(separator: " / ")
    lines.append("  load average 1m/5m/15m: \(loadStr) on \(report.cpu.logicalCores) logical cores")
    if let b = report.battery {
        lines.append("== battery ==")
        lines.append("  \(b.percentage)% \(b.state) (charging: \(b.charging))")
    }
    if let t = report.thermal {
        lines.append("== thermal ==")
        lines.append("  \(t.state)")
    }
    lines.append("== top pressure sources (scan budget \(report.topSources.budgetMs)ms\(report.topSources.truncated ? ", truncated" : "")) ==")
    lines.append("  largest:")
    if report.topSources.largest.isEmpty {
        lines.append("    (none found)")
    }
    for s in report.topSources.largest {
        lines.append("    \(HumanFormat.bytes(s.bytes))  \(s.category)  \(s.path)  \(s.ageDays)d old  \(s.safe ? "safe" : "unsafe")")
    }
    lines.append("  oldest:")
    if report.topSources.oldest.isEmpty {
        lines.append("    (none found)")
    }
    for s in report.topSources.oldest {
        lines.append("    \(HumanFormat.bytes(s.bytes))  \(s.category)  \(s.path)  \(s.ageDays)d old  \(s.safe ? "safe" : "unsafe")")
    }
    for e in report.errors {
        lines.append("error: \(e.path): \(e.message)")
    }
    return lines.joined(separator: "\n")
}

func runStatus(json: Bool, config: ScourConfig, git: String?) -> Int32 {
    let report = StatusCollector.collect(config: config, git: git)
    if json {
        print(statusJSON(report))
    } else {
        print(statusPlain(report))
    }
    return report.errors.isEmpty ? 0 : 1
}
