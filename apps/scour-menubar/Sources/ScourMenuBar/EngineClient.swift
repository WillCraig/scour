import Darwin
import Foundation

enum EngineError: Error, Equatable {
    case launchFailed(String)
    case cancelled(events: [ProgressEvent])
    case timedOut
    case schemaMismatch(String)
    case exitFailure(code: Int32, message: String)
}

struct EngineRunOutput {
    var exitCode: Int32
    var stdout: String
    var events: [ProgressEvent]
}

/// Subprocess driver for the scour engine. This is the app's ONLY way
/// of touching the filesystem through the engine: it runs the built
/// `scour` binary, streams its `--progress` NDJSON events from stderr
/// live, and parses the final JSON document from stdout. Schema
/// mismatch throws; there is no fallback behaviour.
final class EngineClient: @unchecked Sendable {
    let binary: String

    private final class RunState: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private(set) var cancelled = false
        private(set) var timedOutFlag = false

        func begin(_ p: Process) {
            lock.lock()
            process = p
            let wasCancelled = cancelled
            lock.unlock()
            if wasCancelled { p.terminate() }
        }

        func terminate(timedOut: Bool = false) {
            lock.lock()
            cancelled = true
            if timedOut { timedOutFlag = true }
            let p = process
            lock.unlock()
            p?.terminate()
        }

        func snapshot() -> (cancelled: Bool, timedOut: Bool) {
            lock.lock(); defer { lock.unlock() }
            return (cancelled, timedOutFlag)
        }

        func reset() {
            lock.lock(); process = nil; cancelled = false; timedOutFlag = false; lock.unlock()
        }
    }

    private final class EventBox: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [ProgressEvent] = []
        func append(_ e: ProgressEvent) { lock.lock(); events.append(e); lock.unlock() }
        func all() -> [ProgressEvent] { lock.lock(); defer { lock.unlock() }; return events }
    }

    private final class DataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func set(_ d: Data) { lock.lock(); data = d; lock.unlock() }
        func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
    }

    private let state = RunState()

    init(binary: String) {
        self.binary = binary
    }

    /// Terminate the in-flight engine subprocess (if any). Used by the
    /// UI Cancel button; SIGTERM goes to the engine only.
    func cancelCurrent() {
        state.terminate()
    }

    // MARK: - core runner

    func run(args: [String], timeoutSeconds: Double? = nil, onEvent: @escaping @Sendable (ProgressEvent) -> Void = { _ in }) async throws -> EngineRunOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        state.reset()
        state.begin(process)

        let eventsBox = EventBox()
        let stdoutBox = DataBox()
        let stdoutDone = DispatchSemaphore(value: 0)
        let stderrDone = DispatchSemaphore(value: 0)

        // Stdout pump: drain to EOF on its own thread (deadlock-free
        // even for multi-megabyte JSON documents).
        let stdoutFD = outPipe.fileHandleForReading.fileDescriptor
        let stdoutThread = Thread {
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = Darwin.read(stdoutFD, &buf, buf.count)
                if n <= 0 { break }
                data.append(contentsOf: buf[0..<n])
            }
            stdoutBox.set(data)
            stdoutDone.signal()
        }
        stdoutThread.start()

        // Stderr pump: line-buffered NDJSON → ProgressEvent callbacks.
        let stderrFD = errPipe.fileHandleForReading.fileDescriptor
        let eventsBoxRef = eventsBox
        let stderrThread = Thread {
            var buf = [UInt8](repeating: 0, count: 8192)
            var pending = ""
            while true {
                let n = Darwin.read(stderrFD, &buf, buf.count)
                if n <= 0 { break }
                pending += String(decoding: buf[0..<n], as: UTF8.self)
                while let nl = pending.firstIndex(of: "\n") {
                    let line = String(pending[..<nl])
                    pending = String(pending[pending.index(after: nl)...])
                    if let ev = ProgressEvent.parse(line: line) {
                        eventsBoxRef.append(ev)
                        onEvent(ev)
                    }
                }
            }
            if let ev = ProgressEvent.parse(line: pending) {
                eventsBoxRef.append(ev)
                onEvent(ev)
            }
            stderrDone.signal()
        }
        stderrThread.start()

        // Optional timeout → terminate (reported as timedOut).
        var timeoutTask: Task<Void, Never>?
        if let timeoutSeconds {
            let stateRef = state
            timeoutTask = Task {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                stateRef.terminate(timedOut: true)
            }
        }

        // Termination (handler set before launch to avoid races).
        let launchedBox = DataBox()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in cont.resume() }
            do {
                try process.run()
                launchedBox.set(Data([1]))
            } catch {
                cont.resume()
            }
        }
        guard !launchedBox.get().isEmpty else {
            throw EngineError.launchFailed("could not launch engine at \(binary)")
        }
        timeoutTask?.cancel()

        // Pipes reach EOF once the engine (and anything it spawned that
        // inherited the fds) is gone; wait for both pumps to drain so
        // no trailing output is lost.
        await Self.waitForSemaphore(stdoutDone)
        await Self.waitForSemaphore(stderrDone)

        let snap = state.snapshot()
        if snap.cancelled && snap.timedOut { throw EngineError.timedOut }
        if snap.cancelled { throw EngineError.cancelled(events: eventsBox.all()) }

        let stdout = String(decoding: stdoutBox.get(), as: UTF8.self)
        return EngineRunOutput(exitCode: process.terminationStatus, stdout: stdout, events: eventsBox.all())
    }

    /// Wait on a semaphore without blocking a cooperative thread:
    /// the blocking wait happens on a GCD worker, the async caller
    /// suspends on the continuation.
    static func waitForSemaphore(_ sem: DispatchSemaphore) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                sem.wait()
                cont.resume()
            }
        }
    }

    // MARK: - typed commands

    private func decodeScan(_ output: EngineRunOutput) throws -> ScanResult {
        guard [0, 1].contains(output.exitCode) else {
            throw EngineError.exitFailure(code: output.exitCode, message: String(output.stdout.prefix(300)))
        }
        guard let data = output.stdout.data(using: .utf8),
              let result = try? JSONDecoder().decode(ScanResult.self, from: data) else {
            throw EngineError.schemaMismatch("Engine output was not a schema_version 1 scan/clean JSON document.")
        }
        guard result.isSchemaCompatible else {
            throw EngineError.schemaMismatch("Engine schema_version \(result.schemaVersion) (tool \(result.tool.name)) is not supported; this app speaks schema_version 1.")
        }
        return result
    }

    func scan(options: EngineScanOptions = EngineScanOptions(), onEvent: @escaping @Sendable (ProgressEvent) -> Void = { _ in }) async throws -> (result: ScanResult, output: EngineRunOutput) {
        let output = try await run(args: ["scan", "--json", "--progress"] + options.arguments, onEvent: onEvent)
        return (try decodeScan(output), output)
    }

    func doctor() async throws -> DoctorResult {
        let output = try await run(args: ["doctor", "--json"], timeoutSeconds: 30)
        guard [0, 1].contains(output.exitCode) else {
            throw EngineError.exitFailure(code: output.exitCode, message: String(output.stdout.prefix(300)))
        }
        guard let data = output.stdout.data(using: .utf8),
              let result = try? JSONDecoder().decode(DoctorResult.self, from: data) else {
            throw EngineError.schemaMismatch("Engine doctor output was not schema_version 1 JSON.")
        }
        guard result.isSchemaCompatible else {
            throw EngineError.schemaMismatch("Engine doctor schema_version \(result.schemaVersion) is not supported.")
        }
        return result
    }

    func cleanDryRun(selectionFile: String?, options: EngineScanOptions = EngineScanOptions(), onEvent: @escaping @Sendable (ProgressEvent) -> Void = { _ in }) async throws -> (result: ScanResult, output: EngineRunOutput) {
        var args = ["clean", "--json", "--progress"] + options.arguments
        if let selectionFile { args += ["--selection-file", selectionFile] }
        let output = try await run(args: args, onEvent: onEvent)
        return (try decodeScan(output), output)
    }

    func cleanApply(selectionFile: String, options: EngineScanOptions = EngineScanOptions(), onEvent: @escaping @Sendable (ProgressEvent) -> Void = { _ in }) async throws -> (result: ScanResult, output: EngineRunOutput) {
        var args = ["clean", "--json", "--progress", "--apply"] + options.arguments
        args += ["--selection-file", selectionFile]
        let output = try await run(args: args, onEvent: onEvent)
        return (try decodeScan(output), output)
    }

    // MARK: - probes for the compatibility gate

    func probeVersion() async throws -> String {
        let output = try await run(args: ["--version"], timeoutSeconds: 10)
        let text = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("scour ") else { return "" }
        return String(text.dropFirst("scour ".count)).trimmingCharacters(in: .whitespaces)
    }

    func probeHelpHasV12Capabilities() async throws -> Bool {
        let output = try await run(args: ["--help"], timeoutSeconds: 10)
        return output.stdout.contains("--progress") && output.stdout.contains("--selection-file")
    }
}
