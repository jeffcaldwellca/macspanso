import XCTest
import AppKit
@testable import macspanso

/// Controllable clock shared by the grace-window and secret-access tests.
final class TestClock {
    var now = Date(timeIntervalSince1970: 1_000_000)
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

final class GraceWindowTests: XCTestCase {
    private var clock: TestClock!
    private var grace: GraceWindow!

    override func setUp() {
        clock = TestClock()
        let clock = self.clock!
        grace = GraceWindow(now: { clock.now })
    }

    func testClosedBeforeAnyAuthentication() {
        XCTAssertFalse(grace.isOpen(minutes: 2))
    }

    func testOpenWithinMinutesOfRecord() {
        grace.record()
        clock.advance(119)
        XCTAssertTrue(grace.isOpen(minutes: 2))
    }

    func testClosedAfterMinutesElapse() {
        grace.record()
        clock.advance(121)
        XCTAssertFalse(grace.isOpen(minutes: 2))
    }

    func testZeroMinutesIsNeverOpen() {
        grace.record()
        XCTAssertFalse(grace.isOpen(minutes: 0))
    }

    func testClockGoingBackwardsClosesWindow() {
        grace.record()
        clock.advance(-10)
        XCTAssertFalse(grace.isOpen(minutes: 2))
    }

    func testClearClosesWindow() {
        grace.record()
        grace.clear()
        XCTAssertFalse(grace.isOpen(minutes: 15))
    }

    func testRetypePassIsOneShotPerSecret() {
        let a = UUID(), b = UUID()
        grace.grantRetypePass(for: a)
        XCTAssertFalse(grace.consumeRetypePass(for: b))
        XCTAssertTrue(grace.consumeRetypePass(for: a))
        XCTAssertFalse(grace.consumeRetypePass(for: a))
    }

    func testRetypePassExpiresAfterSixtySeconds() {
        let a = UUID()
        grace.grantRetypePass(for: a)
        clock.advance(59)
        XCTAssertTrue(grace.consumeRetypePass(for: a))
        grace.grantRetypePass(for: a)
        clock.advance(61)
        XCTAssertFalse(grace.consumeRetypePass(for: a))
    }

    func testClearRemovesRetypePasses() {
        let a = UUID()
        grace.grantRetypePass(for: a)
        grace.clear()
        XCTAssertFalse(grace.consumeRetypePass(for: a))
    }

    func testSystemEventsClearWindow() {
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        grace.observeSystemEvents(workspaceCenter: workspace, distributedCenter: distributed)

        let events: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.screensDidSleepNotification),
            (workspace, NSWorkspace.willSleepNotification),
            (workspace, NSWorkspace.sessionDidResignActiveNotification),
            (distributed, Notification.Name("com.apple.screenIsLocked")),
        ]
        for (center, name) in events {
            grace.record()
            XCTAssertTrue(grace.isOpen(minutes: 2))
            center.post(name: name, object: nil)
            XCTAssertFalse(grace.isOpen(minutes: 2), "\(name.rawValue) should clear the grace window")
        }
    }

    func testUnrelatedNotificationDoesNotClear() {
        let workspace = NotificationCenter()
        grace.observeSystemEvents(workspaceCenter: workspace, distributedCenter: NotificationCenter())
        grace.record()
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertTrue(grace.isOpen(minutes: 2))
    }
}
