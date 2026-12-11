import XCTest

final class ComposerLayoutUITests: XCTestCase {
    func testLongModelTitleFitsAndDraftCanGrow() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "--ui-testing-long-model", "-AppleLanguages", "(en)"]
        app.launch()

        let model = app.buttons["modelSelector"]
        XCTAssertTrue(model.waitForExistence(timeout: 10))
        XCTAssertTrue(model.label.contains("for compact composer layout"))
        let attach = app.buttons["Attach images"]
        let send = app.buttons["Send message"]
        XCTAssertGreaterThanOrEqual(model.frame.height, 43.99)
        XCTAssertLessThanOrEqual(model.frame.height, 46)
        XCTAssertLessThanOrEqual(attach.frame.maxX, model.frame.minX)
        XCTAssertLessThanOrEqual(model.frame.maxX, send.frame.minX)
        XCTAssertFalse(send.isEnabled)

        let field = app.textFields["messageInput"].firstMatch
        let composer = field.exists ? field : app.textViews["messageInput"].firstMatch
        composer.tap()
        let keyboard = app.keyboards.firstMatch
        if !keyboard.waitForExistence(timeout: 3) { composer.tap() }
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        composer.typeText("First line\nSecond line")
        XCTAssertTrue((composer.value as? String)?.contains("Second line") == true)
        XCTAssertLessThanOrEqual(send.frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "28-composer-compact-label"
        shot.lifetime = .keepAlways
        add(shot)

        model.tap()
        let option = app.buttons["model-option-swift-fixture"]
        XCTAssertTrue(option.waitForExistence(timeout: 8))
        XCTAssertTrue(option.label.contains("for compact composer layout"))
    }

    func testBlankTranscriptTapPreservesDraftAndSendDismissesKeyboard() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "--ui-testing-native-send", "-AppleLanguages", "(en)"]
        app.launch()

        let transcript = app.scrollViews["transcriptViewport"]
        XCTAssertTrue(transcript.waitForExistence(timeout: 10))
        let field = app.textFields["messageInput"].firstMatch
        let composer = field.exists ? field : app.textViews["messageInput"].firstMatch
        let keyboard = app.keyboards.firstMatch

        composer.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        composer.typeText("Fixture native prompt")
        transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.7)).tap()
        let dismissed = NSPredicate(format: "exists == false")
        expectation(for: dismissed, evaluatedWith: keyboard)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(composer.value as? String, "Fixture native prompt")

        composer.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        app.buttons["Send message"].tap()
        expectation(for: dismissed, evaluatedWith: keyboard)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(app.staticTexts.matching(identifier: "Fixture native prompt").count, 1)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Fixture native reply"))
            .firstMatch.waitForExistence(timeout: 8))
        app.buttons.matching(identifier: "assistantMessageOptions").firstMatch.tap()
        XCTAssertTrue(app.buttons["Copy message"].waitForExistence(timeout: 5))
    }

}
