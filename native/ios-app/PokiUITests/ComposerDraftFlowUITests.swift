import XCTest

final class ComposerDraftFlowUITests: XCTestCase {
    func testSameDraftSurvivesFullAppConversationChange() {
        let app = XCUIApplication()
        app.launchArguments = ["-pokiScreen", "chat", "-pokiUITestComposerDraft",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let wifiOnly = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["仅限无线局域网"]
        if wifiOnly.waitForExistence(timeout: 3) { wifiOnly.tap() }
        let field = app.textViews["capsule.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        field.typeText("31415926")
        app.buttons["composer.main"].tap()
        XCTAssertTrue(app.staticTexts["Synthetic reply finished."].waitForExistence(timeout: 15),
                      "The real send path must consume the local response before switching conversations")
        let fresh = app.buttons["home.newChat"]
        let enabled = NSPredicate(format: "enabled == true")
        expectation(for: enabled, evaluatedWith: fresh)
        waitForExpectations(timeout: 20)
        let release = app.buttons["composer.cleanup.release"]
        XCTAssertTrue(release.waitForExistence(timeout: 5), "The prior send cleanup must still be pending")
        fresh.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("31415926")
        XCTAssertEqual(field.value as? String, "31415926", "The complete new draft must be present before old cleanup")
        XCTAssertTrue(release.exists, "New draft must be entered before releasing the old cleanup")
        release.tap()
        XCTAssertTrue(app.staticTexts["composer.cleanup.finished"].waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "31415926")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Full app new conversation keeps identical draft"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
