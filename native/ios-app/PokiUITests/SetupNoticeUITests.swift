import XCTest

@MainActor
final class SetupNoticeUITests: XCTestCase {
    func testClashOffersItsOwnLoopbackConfiguration() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-pokiScreen", "setup", "-pokiSetupStep", "2",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let all = app.buttons["loopback.showAll"]
        XCTAssertTrue(all.waitForExistence(timeout: 15))
        all.tap()
        capture("Proxy choices", in: app)

        let clash = app.buttons["loopback.pick.clash-ios"]
        for _ in 0..<4 where !clash.isHittable { app.swipeUp() }
        XCTAssertTrue(clash.isHittable)
        clash.tap()
        let configurationCenter = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Configuration Center")).firstMatch
        for _ in 0..<4 where !configurationCenter.isHittable { app.swipeUp() }
        XCTAssertTrue(configurationCenter.isHittable)

        let directPath = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "TestFlight 1.0.20 (237)")).firstMatch
        for _ in 0..<4 where !directPath.isHittable { app.swipeUp() }
        XCTAssertTrue(directPath.isHittable)
        capture("Clash UI path", in: app)

        let copy = app.buttons["loopback.copySnippet"]
        for _ in 0..<4 where !copy.isHittable { app.swipeUp() }
        XCTAssertTrue(copy.isHittable)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "loopback-address:")).firstMatch.exists)
        XCTAssertFalse(app.buttons["Open Clash for iOS"].exists)
        capture("Clash setup", in: app)
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testDecliningLocationLeavesInlineInstructionsInsteadOfAnotherAlert() {
        let app = XCUIApplication()
        app.launchArguments = ["-pokiScreen", "setup", "-pokiSetupStep", "5", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.resetAuthorizationStatus(for: .location)
        app.launch()

        let location = app.buttons["background.location"]
        XCTAssertTrue(location.waitForExistence(timeout: 15))
        location.tap()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let decline = springboard.buttons.matching(NSPredicate(format: "label MATCHES %@", "Don.t Allow")).firstMatch
        XCTAssertTrue(decline.waitForExistence(timeout: 10))
        decline.tap()

        let help = app.staticTexts["Set Location to Always in Settings to finish this step. Poki never records your location."]
        XCTAssertTrue(help.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts["Choose Always"].exists)
    }
}
