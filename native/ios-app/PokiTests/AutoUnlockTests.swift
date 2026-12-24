#if targetEnvironment(simulator)
import Darwin
import os
import PokiCore
import Security
import SwiftUI
import UIKit
import XCTest
@testable import Poki

@MainActor
final class AutoUnlockTests: XCTestCase {
    func testAutomaticUnlockIsAvailableByDefaultOnIPhoneWhileOptInStaysOff() async throws {
        let native = UnlockSession()
        let model = AppModel(launcher: FakeLauncher(), pairer: FakePairing(), automation: native)
        try XCTSkipUnless(!model.autoUnlock.enabled, "This simulator already has an automatic unlock configuration")
        defer { tearDown(model) }

        XCTAssertTrue(AppModel.automaticUnlockAvailable, "Automatic Unlock must be available without a Testing Options experiment")
        XCTAssertTrue(model.supportsAutoUnlock, "Automatic Unlock must be supported on iPhone by default")
        XCTAssertFalse(model.autoUnlock.enabled, "Automatic Unlock must stay opt-in off until a passcode is saved")

        let outcome = await model.host.unlockForLocalTask(timeout: 8)
        XCTAssertEqual(outcome, .skipped, "An unconfigured phone must skip automatic unlock")
        XCTAssertEqual(native.submissions, 0)
        XCTAssertFalse(native.isOpen)
    }

    func testSettingsMainLayerShowsAutomaticUnlockBelowFaceIDAndHidesDuplicateEntries() async throws {
        let localization = HostLocalizationSnapshot.capture()
        AppLocalization.shared.preference = "en"
        let native = UnlockSession(result: .submissionUnconfirmed)
        let model = AppModel(launcher: FakeLauncher(), pairer: FakePairing(), automation: native)
        let chat = ChatModel(app: model)
        try XCTSkipUnless(!model.autoUnlock.enabled, "This simulator already has an automatic unlock configuration")
        defer {
            tearDown(model)
            localization.restore()
        }

        let (detailsWindow, closeDetails) = try renderWindow(
            PokiDetailsView(openSetup: {}, path: .constant(NavigationPath()))
                .environment(model)
                .environment(chat)
                .environment(\.locale, AppLocalization.locale),
            waitForIdentifier: "security.lock"
        )
        defer { closeDetails() }

        let faceIDRow = try XCTUnwrap(accessibilityElement(identifier: "security.lock", in: detailsWindow))
        let agentsRow = try XCTUnwrap(accessibilityElement(identifier: "moreSettings.agentsAndRelay", in: detailsWindow))
        let autoUnlockRowOff = try XCTUnwrap(
            accessibilityElement(identifier: "security.autoUnlock", in: detailsWindow),
            "Settings › Safety and Access must expose Automatic Unlock"
        )
        XCTAssertGreaterThan(autoUnlockRowOff.accessibilityFrame.minY, faceIDRow.accessibilityFrame.minY,
                             "Automatic Unlock must sit directly below Face ID & Passcode")
        XCTAssertLessThan(autoUnlockRowOff.accessibilityFrame.minY, agentsRow.accessibilityFrame.minY,
                          "Automatic Unlock must sit above External Connections")
        XCTAssertTrue(visibleTexts(in: autoUnlockRowOff).contains { $0.contains("Off") },
                      "Expected Off state on Settings row, got \(visibleTexts(in: autoUnlockRowOff))")

        try model.autoUnlock.save("046215")
        settle {
            guard let row = self.accessibilityElement(identifier: "security.autoUnlock", in: detailsWindow) else { return false }
            return self.visibleTexts(in: row).contains { $0.contains("On") }
        }
        let autoUnlockRowOn = try XCTUnwrap(accessibilityElement(identifier: "security.autoUnlock", in: detailsWindow))
        XCTAssertTrue(visibleTexts(in: autoUnlockRowOn).contains { $0.contains("On") },
                      "Expected On state on Settings row, got \(visibleTexts(in: autoUnlockRowOn))")

        let failedOutcome = await model.autoUnlock.unlock(using: native, session: .beforeTask, timeout: 8)
        XCTAssertEqual(failedOutcome, .failed)
        XCTAssertTrue(model.autoUnlock.needsPasscode)
        settle {
            guard let row = self.accessibilityElement(identifier: "security.autoUnlock", in: detailsWindow) else { return false }
            return self.visibleTexts(in: row).contains { $0.contains("Update Passcode") }
        }
        let autoUnlockRowWarn = try XCTUnwrap(accessibilityElement(identifier: "security.autoUnlock", in: detailsWindow))
        XCTAssertTrue(visibleTexts(in: autoUnlockRowWarn).contains { $0.contains("Update Passcode") },
                      "Expected warning value on Settings row after unconfirmed unlock, got \(visibleTexts(in: autoUnlockRowWarn))")
        closeDetails()

        let (setupWindow, closeSetup) = try renderWindow(
            NavigationStack { SetupSettingsPage(path: .constant(NavigationPath())) }
                .environment(model)
                .environment(chat)
                .environment(\.locale, AppLocalization.locale),
            waitForLabelContaining: "Guide Me"
        )
        defer { closeSetup() }
        XCTAssertNil(accessibilityElement(identifier: "autoUnlock.toggle", in: setupWindow),
                     "Setup must not duplicate Automatic Unlock")
        closeSetup()

        let (approvalsWindow, closeApprovals) = try renderWindow(
            NavigationStack { ApprovalsSettingsView() }
                .environment(model)
                .environment(\.locale, AppLocalization.locale),
            waitForIdentifier: "approvals.mode"
        )
        defer { closeApprovals() }
        XCTAssertNil(accessibilityElement(identifier: "autoUnlock.toggle", in: approvalsWindow),
                     "Approvals must not duplicate Automatic Unlock")
        closeApprovals()

        let (testingWindow, closeTesting) = try renderWindow(
            NavigationStack { TestingOptionsView() }
                .environment(model)
                .environment(\.locale, AppLocalization.locale),
            waitForLabelContaining: "ask_poki Tool"
        )
        defer { closeTesting() }
        XCTAssertNil(accessibilityElement(identifier: "testing.automaticUnlock", in: testingWindow),
                     "Testing Options must no longer expose the Automatic Unlock experimental switch")
        closeTesting()

        let (subpageWindow, closeSubpage) = try renderWindow(
            NavigationStack { AutoUnlockSettingsView().settingsPage() }
                .environment(model)
                .environment(\.locale, AppLocalization.locale),
            waitForIdentifier: "autoUnlock.toggle"
        )
        defer { closeSubpage() }
        XCTAssertNotNil(accessibilityElement(identifier: "autoUnlock.toggle", in: subpageWindow),
                        "Automatic Unlock subpage must show the toggle")
        XCTAssertNotNil(accessibilityElement(identifier: "autoUnlock.updatePasscode", in: subpageWindow),
                        "Automatic Unlock subpage must offer Update Passcode when enabled")
        try model.autoUnlock.disable()
        settle {
            self.accessibilityElement(identifier: "autoUnlock.updatePasscode", in: subpageWindow) == nil
        }
        XCTAssertNil(accessibilityElement(identifier: "autoUnlock.updatePasscode", in: subpageWindow),
                     "Automatic Unlock subpage must hide Update Passcode once disabled")
    }

    func testRunnerLocalUnlockSubmitsSavedPasscodeAndStopsAfterDisable() async throws {
        let (model, native) = try runnerModelWithASavedPasscode()
        defer { tearDown(model) }

        let outcome = await model.host.unlockForLocalTask(timeout: 8)
        XCTAssertEqual(outcome, .unlocked, "A saved opt-in unlocks for a local task")
        XCTAssertEqual(native.submissions, 1, "One attempt only")
        XCTAssertFalse(native.isOpen, "The temporary unlock session must be closed afterwards")

        try model.autoUnlock.disable()
        let disabledOutcome = await model.host.unlockForLocalTask(timeout: 8)
        XCTAssertEqual(disabledOutcome, .skipped, "Disabling Automatic Unlock must stop future unlock attempts")
        XCTAssertEqual(native.submissions, 1, "No passcode submission after disable")
    }

    func testFailedBeforeTaskUnlockClosesItsTemporarySession() async throws {
        let setting = AutoUnlock()
        guard !setting.enabled else {
            throw XCTSkip("This simulator already has an automatic unlock configuration")
        }
        defer { try? setting.disable() }
        try setting.save("046215")

        let native = UnlockSession(result: .submissionUnconfirmed)
        let outcome = await setting.unlock(using: native, session: .beforeTask, timeout: 8)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(native.submissions, 1)
        XCTAssertTrue(setting.needsPasscode, "Unconfirmed submission proves the session was open during entry")
        XCTAssertFalse(native.isOpen, "A failed before-task unlock must close the session it opened")
    }

    private func runnerModelWithASavedPasscode() throws -> (AppModel, UnlockSession) {
        let native = UnlockSession()
        let model = AppModel(launcher: FakeLauncher(), pairer: FakePairing(), automation: native)
        try XCTSkipUnless(model.automationPath == .runner, "Launch the test host with -automationPath runner")
        try XCTSkipUnless(!model.autoUnlock.enabled, "This simulator already has an automatic unlock configuration")
        model.setup.loopback = .proxy
        model.loopback.simulate(.working(ms: 9))
        _ = model.setRelay("https://relay.invalid")
        model.startSession()
        XCTAssertTrue(model.sessionOn)
        try model.autoUnlock.save("046215")
        return (model, native)
    }

    private func tearDown(_ model: AppModel) {
        try? model.autoUnlock.disable()
        model.stopSession()
        UserDefaults.standard.removeObject(forKey: "relayAddress")
        UserDefaults.standard.removeObject(forKey: "relayEnabled")
        UserDefaults.standard.removeObject(forKey: "wantsOn")
    }

    func testFailedPasscodeDeletionKeepsAutomaticUnlockOnUntilRetrySucceeds() throws {
        let process = dlopen(nil, RTLD_LAZY)
        let symbol = dlsym(process, "poki_test_fail_next_auto_unlock_delete")
        try XCTSkipUnless(symbol != nil, "Run scripts/auto-unlock-deletion-tests.sh to inject the Keychain error")
        let failNextDelete = unsafeBitCast(try XCTUnwrap(symbol), to: (@convention(c) (CInt) -> Void).self)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "nz.zheha.poki",
            kSecAttrAccount as String: "device-unlock.passcode.v1",
        ]
        let setting = AutoUnlock()
        guard !setting.enabled, SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound else {
            throw XCTSkip("This simulator already has an automatic unlock configuration")
        }
        defer {
            failNextDelete(0)
            try? setting.disable()
        }

        try setting.save("046215")
        failNextDelete(1)
        XCTAssertThrowsError(try setting.disable()) { error in
            XCTAssertEqual((error as NSError).code, Int(errSecInteractionNotAllowed))
        }
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, nil), errSecSuccess)
        XCTAssertTrue(setting.enabled, "A failed deletion must leave the switch on")
        XCTAssertTrue(AutoUnlock().enabled, "A failed deletion must leave the saved setting on")
        XCTAssertTrue(setting.deletionFailed)
        XCTAssertTrue(AutoUnlock().deletionFailed, "The retry must still be offered when settings are read again")

        try setting.disable()
        XCTAssertFalse(setting.enabled)
        XCTAssertFalse(AutoUnlock().enabled)
        XCTAssertFalse(AutoUnlock().deletionFailed)
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, nil), errSecItemNotFound)
    }

    func testSavingAndTurningOffAutomaticUnlockUpdatesThePrivateKeychain() throws {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "nz.zheha.poki",
            kSecAttrAccount as String: "device-unlock.passcode.v1",
            kSecReturnAttributes as String: true,
        ]
        let setting = AutoUnlock()
        guard !setting.enabled, SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound else {
            throw XCTSkip("This simulator already has an automatic unlock configuration")
        }
        defer { try? setting.disable() }

        XCTAssertFalse(setting.enabled)
        // Alphanumeric passcodes of 4 to 128 characters are accepted; three digits are not.
        XCTAssertThrowsError(try setting.save("123"))
        XCTAssertFalse(AutoUnlock().enabled)
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, nil), errSecItemNotFound)

        let fakePasscode = "046215"
        try setting.save(fakePasscode)
        XCTAssertTrue(AutoUnlock().enabled)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &result), errSecSuccess)
        let item = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(item[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertFalse(item[kSecAttrSynchronizable as String] as? Bool ?? false)
        XCTAssertTrue(item[kSecValueData as String] as? Data == Data(fakePasscode.utf8))

        try setting.disable()
        XCTAssertFalse(AutoUnlock().enabled)
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, nil), errSecItemNotFound)
    }

    func testFailedPasscodeUpdateKeepsTheSavedPasscodeAndSwitchOn() throws {
        let symbol = dlsym(dlopen(nil, RTLD_LAZY), "poki_test_fail_next_auto_unlock_write")
        try XCTSkipUnless(symbol != nil, "Run scripts/auto-unlock-deletion-tests.sh to inject the Keychain error")
        let failNextWrite = unsafeBitCast(try XCTUnwrap(symbol), to: (@convention(c) (CInt) -> Void).self)
        let account = "device-unlock.passcode.v1"
        let setting = AutoUnlock()
        guard !setting.enabled, try Keychain.read(account) == nil else {
            throw XCTSkip("This simulator already has an automatic unlock configuration")
        }
        defer {
            failNextWrite(0)
            try? setting.disable()
        }

        let original = "046215"
        let replacement = "517406"
        try setting.save(original)
        failNextWrite(1)
        XCTAssertThrowsError(try setting.save(replacement))
        XCTAssertTrue(try Keychain.read(account) == Data(original.utf8), "A failed update must keep the saved passcode")
        XCTAssertTrue(setting.enabled, "The switch must still be on after the update fails")
        XCTAssertTrue(AutoUnlock().enabled, "The enabled setting must survive reopening Settings")
        XCTAssertFalse(setting.deletionFailed, "The update failed, not a request to turn off Automatic Unlock")

        try setting.save(replacement)
        XCTAssertTrue(try Keychain.read(account) == Data(replacement.utf8), "Retry must replace the passcode")
        XCTAssertTrue(AutoUnlock().enabled)
        try setting.disable()
        XCTAssertNil(try Keychain.read(account))
    }

    private func renderWindow<V: View>(
        _ view: V,
        waitForIdentifier: String? = nil,
        waitForLabelContaining: String? = nil
    ) throws -> (UIWindow, () -> Void) {
        let accessibility = try XCTUnwrap(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
        let isEnabled = unsafeBitCast(try XCTUnwrap(dlsym(accessibility, "_AXSAutomationEnabled")), to: (@convention(c) () -> Int32).self)
        let setEnabled = unsafeBitCast(try XCTUnwrap(dlsym(accessibility, "_AXSSetAutomationEnabled")), to: (@convention(c) (Int32) -> Void).self)
        let previous = isEnabled()
        setEnabled(1)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: scene.screen.bounds.width, height: 2400)
        window.rootViewController = UIHostingController(rootView: view.environment(\.accessibilityEnabled, true))
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        UIAccessibility.post(notification: .screenChanged, argument: window.rootViewController?.view)

        settle {
            if let waitForIdentifier {
                return self.accessibilityElement(identifier: waitForIdentifier, in: window) != nil
            }
            if let waitForLabelContaining {
                return self.visibleTexts(in: window).contains { $0.contains(waitForLabelContaining) }
            }
            return true
        }
        var closed = false
        return (window, {
            guard !closed else { return }
            closed = true
            window.isHidden = true
            setEnabled(previous)
            dlclose(accessibility)
        })
    }

    private func settle(for seconds: TimeInterval = 3, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func accessibilityElement(identifier: String, in root: NSObject) -> NSObject? {
        var pending = [root]
        var visited = Set<ObjectIdentifier>()
        let selector = NSSelectorFromString("accessibilityIdentifier")
        while let item = pending.popLast() {
            guard visited.insert(ObjectIdentifier(item)).inserted else { continue }
            if let view = item as? UIView, view.isHidden || view.alpha <= 0.01 { continue }
            let id = item.responds(to: selector) ? item.perform(selector)?.takeUnretainedValue() as? String : nil
            if id == identifier { return item }
            if let view = item as? UIView { pending.append(contentsOf: view.subviews) }
            if let children = item.accessibilityElements {
                pending.append(contentsOf: children.compactMap { $0 as? NSObject })
            }
            let count = item.accessibilityElementCount()
            if count > 0 && count < 1000 {
                for index in 0..<count {
                    if let child = item.accessibilityElement(at: index) as? NSObject { pending.append(child) }
                }
            }
        }
        return nil
    }

    private func visibleTexts(in root: NSObject) -> [String] {
        var pending = [root]
        var visited = Set<ObjectIdentifier>()
        var result: [String] = []
        while let item = pending.popLast() {
            guard visited.insert(ObjectIdentifier(item)).inserted else { continue }
            if let view = item as? UIView, view.isHidden || view.alpha <= 0.01 { continue }
            if let label = item.accessibilityLabel, !label.isEmpty { result.append(label) }
            if let value = item.accessibilityValue, !value.isEmpty { result.append(value) }
            if let uiLabel = item as? UILabel, let text = uiLabel.text, !text.isEmpty { result.append(text) }
            if let view = item as? UIView { pending.append(contentsOf: view.subviews) }
            if let children = item.accessibilityElements {
                pending.append(contentsOf: children.compactMap { $0 as? NSObject })
            }
            let count = item.accessibilityElementCount()
            if count > 0 && count < 1000 {
                for index in 0..<count {
                    if let child = item.accessibilityElement(at: index) as? NSObject { pending.append(child) }
                }
            }
        }
        return result
    }
}

private final class UnlockSession: InProcessAutomation, @unchecked Sendable {
    private let session = FakeAutomation()
    private let result: PKUnlockResult
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var isOpen: Bool { session.isOpen }
    var submissions: Int { count.withLock { $0 } }
    init(result: PKUnlockResult = .unlocked) { self.result = result }
    func prepare() -> [String: Any] { session.prepare() }
    func close() -> [String: Any] { session.close() }
    func pauseAutomation() -> [String: Any] { session.pauseAutomation() }
    func submitUnlockPasscode(_ passcode: String, timeout: TimeInterval, allowed: @escaping () -> Bool) -> PKUnlockResult {
        count.withLock { $0 += 1 }
        guard isOpen, passcode == "046215", allowed() else { return .unavailable }
        return result
    }
}
#endif
