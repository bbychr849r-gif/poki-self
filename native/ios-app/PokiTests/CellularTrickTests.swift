import XCTest
@testable import Poki

final class CellularTrickTests: XCTestCase {
    func testSeparatedSuccessfulRoundsDoNotProveCellularHold() {
        let interruptions: [(wifi: Bool, cellular: Bool, held: Bool, accepted: Bool)] = [
            (true, true, true, false),
            (false, false, true, false),
            (false, true, false, false),
            (false, true, true, true),
        ]
        for interruption in interruptions {
            var evidence = CellularTrickEvidence()
            evidence.observe(wifi: false, cellular: true, heldRead: true, newConnectionAccepted: false)
            evidence.observe(wifi: interruption.wifi, cellular: interruption.cellular,
                             heldRead: interruption.held, newConnectionAccepted: interruption.accepted)
            evidence.observe(wifi: false, cellular: true, heldRead: true, newConnectionAccepted: false)
            evidence.observe(wifi: false, cellular: true, heldRead: true, newConnectionAccepted: false)
            XCTAssertFalse(evidence.proven, "A broken run cannot contribute to three consecutive cellular rounds: \(interruption)")
            evidence.observe(wifi: false, cellular: true, heldRead: true, newConnectionAccepted: false)
            XCTAssertTrue(evidence.proven, "A new uninterrupted sequence must still be able to prove the hold")
        }
    }

    func testThreeConsecutiveRoundsProveTheHoldAndKeepOpeningEvidence() {
        var evidence = CellularTrickEvidence()
        evidence.observe(wifi: true, cellular: false, heldRead: true, newConnectionAccepted: true)
        for round in 1...3 {
            evidence.observe(wifi: false, cellular: true, heldRead: true, newConnectionAccepted: false)
            XCTAssertEqual(evidence.proven, round == 3)
        }
        XCTAssertTrue(evidence.openedWithoutCellular)
    }

    func testConsecutiveRoundsWithoutObservedOpeningKeepTheQualifiedResult() {
        var evidence = CellularTrickEvidence()
        for _ in 0..<3 {
            evidence.observe(wifi: false, cellular: true, heldRead: true, newConnectionAccepted: false)
        }
        XCTAssertTrue(evidence.proven)
        XCTAssertFalse(evidence.openedWithoutCellular)
    }
}
