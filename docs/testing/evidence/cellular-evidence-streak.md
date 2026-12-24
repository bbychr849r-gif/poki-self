# Recorded test results

These are sanitized excerpts from retained local test logs, not a new device run or the complete xcresult bundle. Device identifiers, signing identities and local paths are omitted.

## Pre-fix extracted counter behavior

Raw local log SHA-256: `43580e5c3865ee25b3de67102e6f479d4d2bd8751cc2b8878da0744e25ea2781`

```text
Test Suite 'Selected tests' started at 2026-11-29 23:06:35.906.
Test Suite 'PokiTests.xctest' started at 2026-11-29 23:06:35.906.
Test Suite 'CellularTrickTests' started at 2026-11-29 23:06:35.906.
Test Case '-[PokiTests.CellularTrickTests testConsecutiveRoundsWithoutObservedOpeningKeepTheQualifiedResult]' started.
Test Case '-[PokiTests.CellularTrickTests testConsecutiveRoundsWithoutObservedOpeningKeepTheQualifiedResult]' passed (0.002 seconds).
Test Case '-[PokiTests.CellularTrickTests testSeparatedSuccessfulRoundsDoNotProveCellularHold]' started.
native/ios-app/PokiTests/CellularTrickTests.swift:19: error: -[PokiTests.CellularTrickTests testSeparatedSuccessfulRoundsDoNotProveCellularHold] : XCTAssertFalse failed - A broken run cannot contribute to three consecutive cellular rounds: (wifi: true, cellular: true, held: true, accepted: false)
native/ios-app/PokiTests/CellularTrickTests.swift:19: error: -[PokiTests.CellularTrickTests testSeparatedSuccessfulRoundsDoNotProveCellularHold] : XCTAssertFalse failed - A broken run cannot contribute to three consecutive cellular rounds: (wifi: false, cellular: false, held: true, accepted: false)
native/ios-app/PokiTests/CellularTrickTests.swift:19: error: -[PokiTests.CellularTrickTests testSeparatedSuccessfulRoundsDoNotProveCellularHold] : XCTAssertFalse failed - A broken run cannot contribute to three consecutive cellular rounds: (wifi: false, cellular: true, held: false, accepted: false)
native/ios-app/PokiTests/CellularTrickTests.swift:19: error: -[PokiTests.CellularTrickTests testSeparatedSuccessfulRoundsDoNotProveCellularHold] : XCTAssertFalse failed - A broken run cannot contribute to three consecutive cellular rounds: (wifi: false, cellular: true, held: true, accepted: true)
Test Case '-[PokiTests.CellularTrickTests testSeparatedSuccessfulRoundsDoNotProveCellularHold]' failed (0.313 seconds).
Test Case '-[PokiTests.CellularTrickTests testThreeConsecutiveRoundsProveTheHoldAndKeepOpeningEvidence]' started.
Test Case '-[PokiTests.CellularTrickTests testThreeConsecutiveRoundsProveTheHoldAndKeepOpeningEvidence]' passed (0.000 seconds).
Test Suite 'CellularTrickTests' failed at 2026-11-29 23:06:36.224.
Executed 3 tests, with 4 failures (0 unexpected) in 0.316 (0.318) seconds
Test Suite 'PokiTests.xctest' failed at 2026-11-29 23:06:36.224.
Executed 3 tests, with 4 failures (0 unexpected) in 0.316 (0.318) seconds
Test Suite 'Selected tests' failed at 2026-11-29 23:06:36.224.
Executed 3 tests, with 4 failures (0 unexpected) in 0.316 (0.319) seconds
** TEST FAILED **
```

## Fixed Simulator regression

Raw local log SHA-256: `b222dd9d1e5f788876e0f8abcf3dcaad096119b0c9f4e18cb1496c45efcbbfee`

```text
Test Suite 'Selected tests' started at 2026-11-29 23:07:50.601.
Test Suite 'PokiTests.xctest' started at 2026-11-29 23:07:50.601.
Test Suite 'CellularTrickTests' started at 2026-11-29 23:07:50.601.
Test Case '-[PokiTests.CellularTrickTests testConsecutiveRoundsWithoutObservedOpeningKeepTheQualifiedResult]' started.
Test Case '-[PokiTests.CellularTrickTests testConsecutiveRoundsWithoutObservedOpeningKeepTheQualifiedResult]' passed (0.002 seconds).
Test Case '-[PokiTests.CellularTrickTests testSeparatedSuccessfulRoundsDoNotProveCellularHold]' started.
Test Case '-[PokiTests.CellularTrickTests testSeparatedSuccessfulRoundsDoNotProveCellularHold]' passed (0.000 seconds).
Test Case '-[PokiTests.CellularTrickTests testThreeConsecutiveRoundsProveTheHoldAndKeepOpeningEvidence]' started.
Test Case '-[PokiTests.CellularTrickTests testThreeConsecutiveRoundsProveTheHoldAndKeepOpeningEvidence]' passed (0.000 seconds).
Test Suite 'CellularTrickTests' passed at 2026-11-29 23:07:50.606.
Executed 3 tests, with 0 failures (0 unexpected) in 0.003 (0.005) seconds
Test Suite 'PokiTests.xctest' passed at 2026-11-29 23:07:50.606.
Executed 3 tests, with 0 failures (0 unexpected) in 0.003 (0.005) seconds
Test Suite 'Selected tests' passed at 2026-11-29 23:07:50.606.
Executed 3 tests, with 0 failures (0 unexpected) in 0.003 (0.006) seconds
** TEST SUCCEEDED **
```

The existing counter logic was extracted unchanged before the failing run. One qualifying round, an interrupting round, then two qualifying rounds incorrectly produced a proof. All four interruption variants failed: Wi-Fi present, cellular absent, held read unavailable/failed, and a newly accepted connection. The fixed helper resets the streak for each interruption and accepts a fresh sequence of three qualifying rounds. Separate tests retain the existing distinction between an observed opening without cellular and a qualified result without that observation.

These are deterministic diagnostic-state tests hosted on iPhone 18 Pro Test, iOS 27.3. They do not open a tunnel, fetch a screen, change connectivity, start a real model, or establish physical cellular behavior. No interface layout or wording changed.
