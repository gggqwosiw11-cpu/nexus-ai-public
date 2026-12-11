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
}
