import XCTest
@testable import Poki

@MainActor
final class HistoryTunnelWaitTests: XCTestCase {
    func testCancellationStopsPollingAfterTheCurrentLookup() async {
        var polls = 0
        var cancel: () -> Void = {}
        let task = Task { () -> Int? in
            await HistoryTunnelWait.answer(within: 0.05) {
                polls += 1
                cancel()
                return nil as Int?
            }
        }
        // Both assignment and the polling task are on the main actor: cancellation is deterministic.
        cancel = { task.cancel() }
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertEqual(polls, 1, "Cancellation must not turn the delay into busy polling")
    }

    func testAlreadyCancelledWaitDoesNotReadAnAnswer() async {
        var polls = 0
        let task = Task { () -> Int? in
            await HistoryTunnelWait.answer(within: 0) {
                polls += 1
                return 42
            }
        }
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertEqual(polls, 0)
    }

    func testAvailableAnswerReturnsImmediately() async {
        var polls = 0
        let result = await HistoryTunnelWait.answer(within: 1) {
            polls += 1
            return 42
        }
        XCTAssertEqual(result, 42)
        XCTAssertEqual(polls, 1)
    }

    func testTimeoutStillChecksTheLatestAnswer() async {
        let answer = await HistoryTunnelWait.answer(within: 0) { 42 }
        XCTAssertEqual(answer, 42)
        let missing: Int? = await HistoryTunnelWait.answer(within: 0) { nil }
        XCTAssertNil(missing)
    }
}
