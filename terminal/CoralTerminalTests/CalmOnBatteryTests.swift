import Darwin
import Foundation
import XCTest
@testable import CoralTerminal

/// T1.5: hidden tabs go cold, unfocused ones are paced, and a tab's processes can be measured.
@MainActor
final class CalmOnBatteryTests: XCTestCase {
    /// Like `SurfaceView`, cooling does nothing while it is on screen.
    private final class FakeSurface: CoolableSurface {
        var cooled = 0
        var onScreen = false
        func cool() { if !onScreen { cooled += 1 } }
    }

    // MARK: Hidden surfaces

    func testTheLastToLeaveStaysWarmUntilItsTimeIsUp() async throws {
        let hidden = HiddenSurfaces(warmFor: .milliseconds(50))
        let a = FakeSurface()
        hidden.left(a)
        XCTAssertTrue(hidden.warmSurface === a)
        XCTAssertEqual(a.cooled, 0)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(a.cooled, 1)
        XCTAssertNil(hidden.warmSurface)
    }

    func testOnlyOneStaysWarm() async throws {
        let hidden = HiddenSurfaces(warmFor: .seconds(60))
        let a = FakeSurface(), b = FakeSurface()
        hidden.left(a)
        hidden.left(b)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(a.cooled, 1, "the first went cold when the second left")
        XCTAssertEqual(b.cooled, 0)
        XCTAssertTrue(hidden.warmSurface === b)
    }

    /// A to B, then back to A within the time: B leaves before A is put back, and A must not cool on the way.
    func testFlippingBackKeepsTheWarmOne() async throws {
        let hidden = HiddenSurfaces(warmFor: .seconds(60))
        let a = FakeSurface(), b = FakeSurface()
        hidden.left(a)
        hidden.left(b)
        a.onScreen = true
        hidden.shown(a)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(a.cooled, 0)
        XCTAssertTrue(hidden.warmSurface === b)
    }

    /// Closing a tab takes its surface out of the window first: the one warm before stays warm.
    func testAClosedSurfaceGivesWarmthBack() async throws {
        let hidden = HiddenSurfaces(warmFor: .seconds(60))
        let a = FakeSurface(), closing = FakeSurface()
        hidden.left(a)
        hidden.left(closing)
        hidden.gone(closing)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(a.cooled, 0)
        XCTAssertTrue(hidden.warmSurface === a)
    }

    func testShownAgainInTimeNeverCools() async throws {
        let hidden = HiddenSurfaces(warmFor: .milliseconds(50))
        let a = FakeSurface()
        hidden.left(a)
        hidden.shown(a)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(a.cooled, 0)
        XCTAssertNil(hidden.warmSurface)
    }

    /// A surface that moves from one pane to another leaves and comes back in one pass: it stays as it was.
    func testLeavingAgainRestartsTheWait() async throws {
        let hidden = HiddenSurfaces(warmFor: .milliseconds(200))
        let a = FakeSurface()
        hidden.left(a)
        try await Task.sleep(for: .milliseconds(120))
        hidden.shown(a)
        hidden.left(a)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(a.cooled, 0, "the second wait started over")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(a.cooled, 1)
    }

    // MARK: Pacing

    func testPaceDelay() {
        let ms: UInt64 = 1_000_000
        let last: UInt64 = 1_000 * ms
        // Not paced, nothing waiting, or the host waits for room: now.
        XCTAssertNil(HostFeed.paceDelay(paced: false, pending: true, hostWaiting: false, lastFed: last, now: last + ms))
        XCTAssertNil(HostFeed.paceDelay(paced: true, pending: false, hostWaiting: false, lastFed: last, now: last + ms))
        XCTAssertNil(HostFeed.paceDelay(paced: true, pending: true, hostWaiting: true, lastFed: last, now: last + ms))
        // Paced: the rest of 33 ms, rounded up so the poll never wakes early.
        XCTAssertEqual(HostFeed.paceDelay(paced: true, pending: true, hostWaiting: false, lastFed: last,
                                          now: last + ms), 32)
        XCTAssertEqual(HostFeed.paceDelay(paced: true, pending: true, hostWaiting: false, lastFed: last,
                                          now: last + ms / 2), 33)
        XCTAssertNil(HostFeed.paceDelay(paced: true, pending: true, hostWaiting: false, lastFed: last,
                                        now: last + 33 * ms))
        // Never fed yet.
        XCTAssertNil(HostFeed.paceDelay(paced: true, pending: true, hostWaiting: false, lastFed: 0, now: last))
    }

    // MARK: A tab's processes

    func testUsageCountsTheWholeTree() throws {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        // A child that burns CPU and one that sleeps.
        shell.arguments = ["-c", "(while :; do :; done) & sleep 30 & wait"]
        try shell.run()
        defer {
            for child in ProcessUsage.children(of: shell.processIdentifier) { kill(child, SIGKILL) }
            shell.terminate()
        }
        let root = shell.processIdentifier
        var children: [pid_t] = []
        for _ in 0..<50 where children.count < 2 {
            children = ProcessUsage.children(of: root)
            usleep(20_000)
        }
        XCTAssertEqual(children.count, 2)

        let first = try XCTUnwrap(ProcessUsage.sample(root: root))
        XCTAssertEqual(first.processes, 3)
        XCTAssertGreaterThan(first.memory, 0)
        var meter = UsageMeter()
        let start = DispatchTime.now().uptimeNanoseconds
        XCTAssertNil(meter.update("t", first, at: start).cpu)
        usleep(300_000)
        let second = try XCTUnwrap(ProcessUsage.sample(root: root))
        let reading = meter.update("t", second, at: DispatchTime.now().uptimeNanoseconds)
        let cpu = try XCTUnwrap(reading.cpu)
        XCTAssertGreaterThan(cpu, 0.5, "the busy loop shows as most of a core")
        XCTAssertLessThan(cpu, 1.5)
    }

    func testAGoneProcessHasNoUsage() {
        XCTAssertNil(ProcessUsage.sample(root: 999_999))
        XCTAssertEqual(ProcessUsage.children(of: 999_999), [])
    }

    func testMeterNeverGoesBelowZeroAndForgets() {
        var meter = UsageMeter()
        _ = meter.update("t", ProcessUsage(cpuTime: 5_000, memory: 10, processes: 2), at: 1_000)
        // A child ended and took its time with it.
        let r = meter.update("t", ProcessUsage(cpuTime: 1_000, memory: 5, processes: 1), at: 2_000)
        XCTAssertEqual(r.cpu, 0)
        XCTAssertEqual(r.memory, 5)
        meter.keepOnly([])
        XCTAssertNil(meter.update("t", ProcessUsage(cpuTime: 9_000, memory: 5, processes: 1), at: 3_000).cpu)
    }
}
