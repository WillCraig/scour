import Darwin
import Foundation
import XCTest
@testable import ScourMenuBar

final class EngineLocatorTests: XCTestCase {
    func testDiscoveryOrder() throws {
        let dir = try StubEngine.makeTempDir(testName: "locator")
        defer { try? FileManager.default.removeItem(at: dir) }
        let binDir = dir.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let pathScour = binDir.appendingPathComponent("scour")
        try "x".write(to: pathScour, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pathScour.path)

        let bundled = dir.appendingPathComponent("Contents/Helpers/scour")
        try FileManager.default.createDirectory(at: bundled.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "x".write(to: bundled, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundled.path)

        XCTAssertEqual(
            EngineLocator.locate(overridePath: pathScour.path, bundledCandidates: [bundled.path], searchDirs: [binDir.path]),
            pathScour.path, "override wins")
        XCTAssertEqual(
            EngineLocator.locate(overridePath: nil, bundledCandidates: [bundled.path], searchDirs: [binDir.path]),
            bundled.path, "bundled beats PATH")
        XCTAssertEqual(
            EngineLocator.locate(overridePath: "/nonexistent/scour", bundledCandidates: ["/also/missing/scour"], searchDirs: [binDir.path]),
            pathScour.path, "PATH fallback when override/bundled missing (locate skips non-executables)")
        XCTAssertNil(
            EngineLocator.locate(overridePath: nil, bundledCandidates: [], searchDirs: ["/nonexistent-dir-xyz"]))
    }
}

final class EngineGateTests: XCTestCase {
    private func check(_ stub: StubEngine) async -> EngineAvailability {
        await EngineGate.check(binary: stub.url.path) { EngineClient(binary: $0) }
    }

    func testGoodStubPassesGate() async throws {
        let dir = try StubEngine.makeTempDir(testName: "gate-good")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = try StubEngine.make(in: dir)
        let result = await check(stub)
        XCTAssertEqual(result, .ready(path: stub.url.path, version: "0.1.0"))
    }

    func testWrongSchemaStubFailsGate() async throws {
        let dir = try StubEngine.makeTempDir(testName: "gate-schema")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = try StubEngine.make(in: dir, schema: 99)
        let result = await check(stub)
        guard case .incompatible(let reason) = result else {
            return XCTFail("expected incompatible, got \(result)")
        }
        XCTAssertTrue(reason.contains("schema"), reason)
    }

    func testMissingCapabilitiesFailsGate() async throws {
        let dir = try StubEngine.makeTempDir(testName: "gate-caps")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = try StubEngine.make(in: dir, schema: 1, helpCaps: false)
        let result = await check(stub)
        guard case .incompatible(let reason) = result else {
            return XCTFail("expected incompatible, got \(result)")
        }
        XCTAssertTrue(reason.contains("predates"), reason)
    }

    func testMissingBinaryFailsGate() async {
        let result = await EngineGate.check(binary: "/nonexistent/scour-bin-xyz") { EngineClient(binary: $0) }
        guard case .incompatible = result else {
            return XCTFail("expected incompatible for missing binary, got \(result)")
        }
    }
}

final class EngineClientTests: XCTestCase {
    func testScanStreamsProgressAndParsesJSON() async throws {
        let dir = try StubEngine.makeTempDir(testName: "client-scan")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = try StubEngine.make(in: dir)
        let client = EngineClient(binary: stub.url.path)
        let collector = EventCollector()
        let (result, output) = try await client.scan { collector.append($0) }

        XCTAssertTrue(result.isSchemaCompatible)
        XCTAssertEqual(result.items.count, 4)
        XCTAssertEqual(result.summary.reclaimableBytes, 6144)
        XCTAssertEqual(output.exitCode, 0)

        let events = collector.events
        XCTAssertFalse(events.isEmpty)
        XCTAssertEqual(events.last?.kind, .done)
        XCTAssertEqual(events.last?.totalBytes, 7680)
        XCTAssertEqual(events.last?.reclaimableBytes, 6144)
        XCTAssertTrue(events.contains { $0.phase == "discover" })
        XCTAssertTrue(events.contains { $0.phase == "size" })
        XCTAssertEqual(output.events.count, events.count)
        // Stub was driven with the progress contract flags.
        XCTAssertTrue(stub.argvLines().contains { $0.contains("--progress") && $0.contains("scan") })
    }

    func testDoctorParses() async throws {
        let dir = try StubEngine.makeTempDir(testName: "client-doctor")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = try StubEngine.make(in: dir)
        let doctor = try await EngineClient(binary: stub.url.path).doctor()
        XCTAssertTrue(doctor.checks.map(\.name).contains("config"))
        XCTAssertEqual(doctor.checks.first { $0.name == "config" }?.status, "warn")
    }

    func testSchemaMismatchScanThrows() async throws {
        let dir = try StubEngine.makeTempDir(testName: "client-schema")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = try StubEngine.make(in: dir, schema: 99)
        do {
            _ = try await EngineClient(binary: stub.url.path).scan()
            XCTFail("expected schemaMismatch")
        } catch let e as EngineError {
            guard case .schemaMismatch = e else { return XCTFail("expected schemaMismatch, got \(e)") }
        }
    }

    func testCancelTerminatesSubprocess() async throws {
        let dir = try StubEngine.makeTempDir(testName: "client-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = try StubEngine.make(in: dir, sleepOnScan: true)
        let pidFile = dir.appendingPathComponent("stub.pid")
        setenv("SCOUR_STUB_PIDFILE", pidFile.path, 1)
        defer { unsetenv("SCOUR_STUB_PIDFILE") }

        let client = EngineClient(binary: stub.url.path)
        let started = Date()
        let task = Task { try await client.scan() }

        // Wait until the stub is actually running (pid file written).
        var pid: pid_t = 0
        for _ in 0..<100 {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8),
               let value = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                pid = value
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertGreaterThan(pid, 0, "stub pid file never appeared")

        client.cancelCurrent()
        do {
            _ = try await task.value
            XCTFail("expected cancellation error")
        } catch let e as EngineError {
            guard case .cancelled(let events) = e else {
                return XCTFail("expected cancelled, got \(e)")
            }
            XCTAssertFalse(events.isEmpty, "cancelled error should carry events seen so far")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 15, "cancel must terminate promptly, not wait out the stub sleep")

        // No orphan: the stub process must be gone.
        var alive = true
        for _ in 0..<40 {
            if kill(pid, 0) != 0 && errno == ESRCH { alive = false; break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertFalse(alive, "stub engine process \(pid) still alive after cancel")
    }
}
