import XCTest
@testable import Poki

@MainActor
final class DeferredActivityCleanupTests: XCTestCase {
    func testEndingADeferredActivityClearsItsRunMetadata() {
        let activity = ActivityController()
        activity.canStart = { false }
        activity.start(deviceName: "Test")
        activity.update {
            $0.phase = .working
            $0.headline = "A deferred run"
            $0.plan = .init(steps: ["First", "Second"], current: 1)
            $0.since = Date()
        }
        activity.record(step: "First", ok: true)
        XCTAssertFalse(activity.isRunning)
        XCTAssertEqual(activity.state.stepCount, 1)
        XCTAssertNotNil(activity.state.plan)
        XCTAssertNotNil(activity.state.since)
        XCTAssertNotNil(activity.state.previous)

        activity.end()

        XCTAssertEqual(activity.state.stepCount, 0)
        XCTAssertNil(activity.state.plan)
        XCTAssertNil(activity.state.since)
        XCTAssertNil(activity.state.previous)
        XCTAssertFalse(activity.waitsForWork)
    }
}
