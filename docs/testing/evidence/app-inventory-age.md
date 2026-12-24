# Recorded test results

These are sanitized excerpts from retained local test logs, not a new device run or the complete xcresult bundle. Device identifiers, signing identities and local paths are omitted.

## Pre-fix expired snapshot behavior

Raw local log SHA-256: `634978d1907c23fe297825a5678cef3ec1d73add97c9e120ecda4557628ef155`

```text
Test Suite 'Selected tests' started at 2026-11-29 23:18:53.721.
Test Suite 'PokiTests.xctest' started at 2026-11-29 23:18:53.722.
Test Suite 'InstalledAppFreshnessTests' started at 2026-11-29 23:18:53.722.
Test Case '-[PokiTests.InstalledAppFreshnessTests testAgedInventoryCannotProveAnAppIsMissing]' started.
native/ios-app/PokiTests/InstalledAppFreshnessTests.swift:15: error: -[PokiTests.InstalledAppFreshnessTests testAgedInventoryCannotProveAnAppIsMissing] : XCTAssertNil failed: "false"
native/ios-app/PokiTests/InstalledAppFreshnessTests.swift:17: error: -[PokiTests.InstalledAppFreshnessTests testAgedInventoryCannotProveAnAppIsMissing] : XCTAssertNil failed: "false"
Test Case '-[PokiTests.InstalledAppFreshnessTests testAgedInventoryCannotProveAnAppIsMissing]' failed (0.152 seconds).
Test Case '-[PokiTests.InstalledAppFreshnessTests testInventoryExpiringDuringPurposeSearchLeavesStatusUnknown]' started.
native/ios-app/PokiTests/InstalledAppFreshnessTests.swift:34: error: -[PokiTests.InstalledAppFreshnessTests testInventoryExpiringDuringPurposeSearchLeavesStatusUnknown] : XCTAssertTrue failed - App Store apps for "synthetic purpose", installed ones first (installed checked with this iPhone's app list (0 apps)):
native/ios-app/PokiTests/InstalledAppFreshnessTests.swift:35: error: -[PokiTests.InstalledAppFreshnessTests testInventoryExpiringDuringPurposeSearchLeavesStatusUnknown] : XCTAssertTrue failed - App Store apps for "synthetic purpose", installed ones first (installed checked with this iPhone's app list (0 apps)):
Test Case '-[PokiTests.InstalledAppFreshnessTests testInventoryExpiringDuringPurposeSearchLeavesStatusUnknown]' failed (0.048 seconds).
Test Case '-[PokiTests.InstalledAppFreshnessTests testInventoryExpiringDuringStoreSearchCannotReportNamedAppMissing]' started.
native/ios-app/PokiTests/InstalledAppFreshnessTests.swift:26: error: -[PokiTests.InstalledAppFreshnessTests testInventoryExpiringDuringStoreSearchCannotReportNamedAppMissing] : XCTAssertTrue failed - no app named "Unlisted Fixture" is installed (checked this iPhone's app list (0 apps)). The App Store's matches, NOT installed (launch cannot open them; tell the owner and give the link when the task needs the app):
native/ios-app/PokiTests/InstalledAppFreshnessTests.swift:27: error: -[PokiTests.InstalledAppFreshnessTests testInventoryExpiringDuringStoreSearchCannotReportNamedAppMissing] : XCTAssertTrue failed - no app named "Unlisted Fixture" is installed (checked this iPhone's app list (0 apps)). The App Store's matches, NOT installed (launch cannot open them; tell the owner and give the link when the task needs the app):
Test Case '-[PokiTests.InstalledAppFreshnessTests testInventoryExpiringDuringStoreSearchCannotReportNamedAppMissing]' failed (0.136 seconds).
Test Suite 'InstalledAppFreshnessTests' failed at 2026-11-29 23:18:54.060.
Executed 3 tests, with 6 failures (0 unexpected) in 0.337 (0.338) seconds
Test Suite 'PokiTests.xctest' failed at 2026-11-29 23:18:54.060.
Executed 3 tests, with 6 failures (0 unexpected) in 0.337 (0.338) seconds
Test Suite 'Selected tests' failed at 2026-11-29 23:18:54.061.
Executed 3 tests, with 6 failures (0 unexpected) in 0.337 (0.339) seconds
** TEST FAILED **
```

## Fixed inventory and existing lookup tests

Raw local log SHA-256: `cfa38431d7213feacf1415ee03ce2ec36237d3d3fff8e3fd8ce46ddd16472819`

```text
Test Suite 'Selected tests' started at 2026-11-29 23:20:24.891.
Test Suite 'PokiTests.xctest' started at 2026-11-29 23:20:24.892.
Test Suite 'AppLaunchPromptTests' started at 2026-11-29 23:20:24.892.
Test Case '-[PokiTests.AppLaunchPromptTests testAMissingAppComesWithItsAppStoreLink]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testAMissingAppComesWithItsAppStoreLink]' passed (0.056 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testANameTwoInstalledAppsShareIsNeverPicked]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testANameTwoInstalledAppsShareIsNeverPicked]' passed (0.418 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testAnAppStoreFailureIsNotNoMatch]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testAnAppStoreFailureIsNotNoMatch]' passed (0.016 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testAnEnteredValueNeverReachesTheSavedLogOrTheExport]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testAnEnteredValueNeverReachesTheSavedLogOrTheExport]' passed (0.004 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testAnInstalledAppPastTheStoresThirdResultIsStillFound]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testAnInstalledAppPastTheStoresThirdResultIsStillFound]' passed (0.014 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testAnOldListAfterAFailedRefreshNeverMakesAnAppMissing]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testAnOldListAfterAFailedRefreshNeverMakesAnAppMissing]' passed (0.023 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testAnUnreadableListNeverMakesAnAppMissing]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testAnUnreadableListNeverMakesAnAppMissing]' passed (0.001 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testAPurposeListsInstalledAppsFirst]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testAPurposeListsInstalledAppsFirst]' passed (0.017 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testAskingAboutThisPhoneDoesNotNameThePhoneApp]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testAskingAboutThisPhoneDoesNotNameThePhoneApp]' passed (0.021 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testFindAppAnswersTheInstalledID]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testFindAppAnswersTheInstalledID]' passed (0.019 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testLaunchFailureRequiresHomeScreenSearchBeforeCallingAnAppMissing]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testLaunchFailureRequiresHomeScreenSearchBeforeCallingAnAppMissing]' passed (0.015 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testNamedAppsReachTheModelWithTheirBundleIDs]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testNamedAppsReachTheModelWithTheirBundleIDs]' passed (0.021 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testNamesFindTheInstalledAppExactNameFirst]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testNamesFindTheInstalledAppExactNameFirst]' passed (0.016 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testNumericAliasDoesNotMatchInsideLongerIdentifiers]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testNumericAliasDoesNotMatchInsideLongerIdentifiers]' passed (0.006 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testTheDebugFileKeepsKindsAndFailureCategoriesOnly]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testTheDebugFileKeepsKindsAndFailureCategoriesOnly]' passed (0.002 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testTheDebugFileKeepsTheNewestTwentyTasks]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testTheDebugFileKeepsTheNewestTwentyTasks]' passed (0.009 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testTheModelIsOfferedFindApp]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testTheModelIsOfferedFindApp]' passed (0.010 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testTheStoreSearchReadsPastControlCharacters]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testTheStoreSearchReadsPastControlCharacters]' passed (0.001 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testTheStoresNameFindsAnInstalledAppThePhoneNamesOtherwise]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testTheStoresNameFindsAnInstalledAppThePhoneNamesOtherwise]' passed (0.040 seconds).
Test Case '-[PokiTests.AppLaunchPromptTests testWithoutThePhonesListAnIconSaysInstalled]' started.
Test Case '-[PokiTests.AppLaunchPromptTests testWithoutThePhonesListAnIconSaysInstalled]' passed (0.004 seconds).
Test Suite 'AppLaunchPromptTests' passed at 2026-11-29 23:20:25.612.
Executed 20 tests, with 0 failures (0 unexpected) in 0.714 (0.721) seconds
Test Suite 'DynamicAppsTests' started at 2026-11-29 23:20:25.612.
Test Case '-[PokiTests.DynamicAppsTests testALaunchByNameFallsBackToTheCachedAppList]' started.
Test Case '-[PokiTests.DynamicAppsTests testALaunchByNameFallsBackToTheCachedAppList]' passed (0.002 seconds).
Test Case '-[PokiTests.DynamicAppsTests testALaunchByNamePrefersTheInstalledEditionToTheCachedEdition]' started.
Test Case '-[PokiTests.DynamicAppsTests testALaunchByNamePrefersTheInstalledEditionToTheCachedEdition]' passed (0.001 seconds).
Test Case '-[PokiTests.DynamicAppsTests testAnAccentedNameIsAWordOfItsOwn]' started.
Test Case '-[PokiTests.DynamicAppsTests testAnAccentedNameIsAWordOfItsOwn]' passed (0.001 seconds).
Test Case '-[PokiTests.DynamicAppsTests testANameTwoAppsShareFindsNeither]' started.
Test Case '-[PokiTests.DynamicAppsTests testANameTwoAppsShareFindsNeither]' passed (0.001 seconds).
Test Case '-[PokiTests.DynamicAppsTests testANameTwoAppsShareMakesNoCapsuleInEitherOrder]' started.
Test Case '-[PokiTests.DynamicAppsTests testANameTwoAppsShareMakesNoCapsuleInEitherOrder]' passed (0.002 seconds).
Test Case '-[PokiTests.DynamicAppsTests testANameWithDotsIsAnAppBeforeItIsAnID]' started.
Test Case '-[PokiTests.DynamicAppsTests testANameWithDotsIsAnAppBeforeItIsAnID]' passed (0.001 seconds).
Test Case '-[PokiTests.DynamicAppsTests testAnExplicitBundleIDKeepsTheRequestedEdition]' started.
Test Case '-[PokiTests.DynamicAppsTests testAnExplicitBundleIDKeepsTheRequestedEdition]' passed (0.001 seconds).
Test Case '-[PokiTests.DynamicAppsTests testAnInstalledAppsNameGivesItsBundleIDAndBack]' started.
Test Case '-[PokiTests.DynamicAppsTests testAnInstalledAppsNameGivesItsBundleIDAndBack]' passed (0.001 seconds).
Test Case '-[PokiTests.DynamicAppsTests testConcurrentLookupsShareTheInFlightInventory]' started.
Test Case '-[PokiTests.DynamicAppsTests testConcurrentLookupsShareTheInFlightInventory]' passed (0.014 seconds).
Test Case '-[PokiTests.DynamicAppsTests testInstalledLaunchIDResolvesDynamicAppsWithoutApplicationProxy]' started.
Test Case '-[PokiTests.DynamicAppsTests testInstalledLaunchIDResolvesDynamicAppsWithoutApplicationProxy]' passed (0.032 seconds).
Test Case '-[PokiTests.DynamicAppsTests testInstalledUserAppsBecomeCapsulesCarefully]' started.
Test Case '-[PokiTests.DynamicAppsTests testInstalledUserAppsBecomeCapsulesCarefully]' passed (0.003 seconds).
Test Case '-[PokiTests.DynamicAppsTests testTheIconComesOnceTheListArrivesAndGoesWithTheName]' started.
Test Case '-[PokiTests.DynamicAppsTests testTheIconComesOnceTheListArrivesAndGoesWithTheName]' passed (0.014 seconds).
Test Case '-[PokiTests.DynamicAppsTests testTheSignersAnswerReachesTheNamesTheCapsulesTheIconsAndTheFile]' started.
Test Case '-[PokiTests.DynamicAppsTests testTheSignersAnswerReachesTheNamesTheCapsulesTheIconsAndTheFile]' passed (0.078 seconds).
Test Suite 'DynamicAppsTests' passed at 2026-11-29 23:20:25.764.
Executed 13 tests, with 0 failures (0 unexpected) in 0.149 (0.152) seconds
Test Suite 'InstalledAppFreshnessTests' started at 2026-11-29 23:20:25.764.
Test Case '-[PokiTests.InstalledAppFreshnessTests testAgedInventoryCannotProveAnAppIsMissing]' started.
Test Case '-[PokiTests.InstalledAppFreshnessTests testAgedInventoryCannotProveAnAppIsMissing]' passed (0.000 seconds).
Test Case '-[PokiTests.InstalledAppFreshnessTests testInventoryExpiringDuringPurposeSearchLeavesStatusUnknown]' started.
Test Case '-[PokiTests.InstalledAppFreshnessTests testInventoryExpiringDuringPurposeSearchLeavesStatusUnknown]' passed (0.004 seconds).
Test Case '-[PokiTests.InstalledAppFreshnessTests testInventoryExpiringDuringStoreSearchCannotReportNamedAppMissing]' started.
Test Case '-[PokiTests.InstalledAppFreshnessTests testInventoryExpiringDuringStoreSearchCannotReportNamedAppMissing]' passed (0.001 seconds).
Test Case '-[PokiTests.InstalledAppFreshnessTests testStillFreshSearchCanConfirmAbsence]' started.
Test Case '-[PokiTests.InstalledAppFreshnessTests testStillFreshSearchCanConfirmAbsence]' passed (0.001 seconds).
Test Suite 'InstalledAppFreshnessTests' passed at 2026-11-29 23:20:25.772.
Executed 4 tests, with 0 failures (0 unexpected) in 0.007 (0.008) seconds
Test Suite 'PokiTests.xctest' passed at 2026-11-29 23:20:25.772.
Executed 37 tests, with 0 failures (0 unexpected) in 0.869 (0.880) seconds
Test Suite 'Selected tests' passed at 2026-11-29 23:20:25.772.
Executed 37 tests, with 0 failures (0 unexpected) in 0.869 (0.881) seconds
** TEST SUCCEEDED **
```

A controlled clock advances past the five-minute inventory lifetime while the injected App Store lookup waits. The original code reports the absent app as not installed and describes the list as current; the three pre-fix tests fail six assertions. The fixed four-case suite checks the exact expiry boundary, unknown named/purpose results after an await, continued positive evidence and still-fresh negative evidence.

The full fixed selection passes 37 hosted tests on iPhone 18 Pro Test, iOS 27.3: four freshness regressions, 20 AppLaunchPromptTests and 13 DynamicAppsTests. New fixtures store their app-list cache in temporary directories and inject the phone/App Store results. No real App Store query, phone app inventory request or physical-device operation is performed by those regressions.
