import XCTest
@testable import Poki

#if DEBUG && targetEnvironment(simulator)
@MainActor
final class MacSimulationWaitTests: XCTestCase {
    private func session() -> MacForwardSimulatorSession {
        MacForwardSimulatorSession(spec: .init(mcpURL: nil, token: nil, clearConfig: nil,
            utterance: "Synthetic wait fixture", preferredTool: nil, arguments: nil, resultPath: "unused"))
    }

    func testTimeoutReturnsWithoutWaitingForEventualCompletion() async {
        let session = session()
        let cleanup = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            session.markCompleted(toolOutput: nil, spokenReply: "cleanup")
        }
        defer { cleanup.cancel() }
        let start = ContinuousClock.now
        await session.waitUntilCompleted(timeoutSeconds: 0.02)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(350))
        XCTAssertFalse(session.completed, "The timeout must return before the cleanup completion")
    }

    func testCancellationReturnsWithoutWaitingForCompletion() async {
        let session = session()
        let waiting = Task { @MainActor in await session.waitUntilCompleted(timeoutSeconds: 10) }
        let cleanup = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            session.markCompleted(toolOutput: nil, spokenReply: "cleanup")
        }
        defer { cleanup.cancel(); waiting.cancel() }
        try? await Task.sleep(for: .milliseconds(20))
        let start = ContinuousClock.now
        waiting.cancel()
        await waiting.value
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(350))
        XCTAssertFalse(session.completed)
    }

    func testCancellingOneWaiterLeavesTheOtherWaitingForCompletion() async {
        let session = session()
        let firstReturned = expectation(description: "cancelled waiter returned")
        let secondReturned = expectation(description: "other waiter completed")
        var secondFinished = false
        let first = Task { @MainActor in
            await session.waitUntilCompleted(timeoutSeconds: 5)
            firstReturned.fulfill()
        }
        let second = Task { @MainActor in
            await session.waitUntilCompleted(timeoutSeconds: 5)
            secondFinished = true
            secondReturned.fulfill()
        }
        defer { first.cancel(); second.cancel(); session.markCompleted(toolOutput: nil, spokenReply: "cleanup") }
        try? await Task.sleep(for: .milliseconds(20))
        first.cancel()
        await fulfillment(of: [firstReturned], timeout: 1)
        XCTAssertFalse(secondFinished, "Cancelling one waiter must not release the other")
        session.markCompleted(toolOutput: nil, spokenReply: "done")
        session.markCompleted(toolOutput: nil, spokenReply: "duplicate completion")
        await fulfillment(of: [secondReturned], timeout: 1)
        XCTAssertTrue(secondFinished)
    }

    func testAlreadyCompletedSessionReturnsImmediately() async {
        let session = session()
        session.markCompleted(toolOutput: nil, spokenReply: "done")
        await session.waitUntilCompleted(timeoutSeconds: 10)
        XCTAssertTrue(session.completed)
    }
}
#endif
