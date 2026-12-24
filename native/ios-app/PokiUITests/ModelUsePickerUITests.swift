import XCTest

final class ModelUsePickerUITests: XCTestCase {
    func testChatMenuGroupsSameNameModelsAndAnnouncesTheChosenAccount() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let shortName = "6.2-sol"
        let chat = app.descendants(matching: .any)["models.use.chat"]

        func openModels(accounts: [String]) throws {
            let model = "openai/gpt-6.2-sol"
            let providers: [[String: Any]] = accounts.map { name in
                [
                    "id": UUID().uuidString, "name": name, "model": model, "liveVoice": false,
                    "endpoints": [["id": UUID().uuidString, "url": "http://127.0.0.1/v1", "api": "automatic"]]
                ]
            }
            let data = try JSONSerialization.data(withJSONObject: providers)
            let hex = data.map { String(format: "%02x", $0) }.joined()
            app.launchArguments = [
                "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                "-pokiScreen", "details", "-custom.providers", "<\(hex)>"
            ]
            app.launch()
            let models = app.buttons["details.accountsAndModels"]
            XCTAssertTrue(models.waitForExistence(timeout: 15))
            models.tap()
            XCTAssertTrue(chat.waitForExistence(timeout: 5))
        }

        let accounts = ["Office", "Home"]
        try openModels(accounts: accounts)
        for (index, account) in accounts.enumerated() {
            chat.tap()
            let menu = app.collectionViews.containing(.button, identifier: shortName).firstMatch
            let options = menu.buttons.matching(NSPredicate(format: "label == %@", shortName))
            XCTAssertTrue(options.firstMatch.waitForExistence(timeout: 5))
            XCTAssertEqual(options.count, 2)
            let rows = options.allElementsBoundByIndex.sorted { $0.frame.minY < $1.frame.minY }
            for (section, name) in accounts.enumerated() {
                let title = menu.staticTexts[name]
                XCTAssertTrue(title.exists, "Missing menu heading for \(name)")
                XCTAssertLessThan(title.frame.maxY, rows[section].frame.minY)
                if section > 0 { XCTAssertGreaterThan(title.frame.midY, rows[section - 1].frame.maxY) }
            }
            rows[index].tap()
            XCTAssertEqual(chat.label, "Chat")
            XCTAssertEqual(chat.value as? String, "\(shortName) (\(account))")
        }

        app.terminate()
        try openModels(accounts: ["Office"])
        chat.tap()
        let unique = app.buttons[shortName]
        XCTAssertTrue(unique.waitForExistence(timeout: 5))
        unique.tap()
        XCTAssertEqual(chat.label, "Chat")
        XCTAssertEqual(chat.value as? String, shortName)
    }
}
