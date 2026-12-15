import XCTest

final class ComposerLayoutUITests: XCTestCase {
    func testAttachmentMenuAnchorsToComposerSafeEdgeAndPreservesDraft() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "-AppleLanguages", "(en)"]
        app.launch()

        let attach = app.buttons["Attach images"]
        XCTAssertTrue(attach.waitForExistence(timeout: 10))
        // The idle composer and the last menu action share a safe-area baseline,
        // including on SE (no home indicator) and on phones with an inset.
        let bottom = attach.frame.maxY
        let window = app.windows.firstMatch.frame
        let field = app.textFields["messageInput"].firstMatch
        let composer = field.exists ? field : app.textViews["messageInput"].firstMatch
        composer.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        composer.typeText("Keep this draft")
        attach.tap()
        let files = app.buttons["attachmentFiles"]
        XCTAssertTrue(files.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["attachmentCreateFiles"].exists)
        // UIKit can retain the keyboard accessibility node after dismissing it.
        // Require it to be noninteractive and check the panel against the idle
        // safe-area baseline below so a visible/inset keyboard still fails.
        let keyboardHidden = NSPredicate { _, _ in
            !keyboard.exists || !keyboard.isHittable
        }
        expectation(for: keyboardHidden, evaluatedWith: keyboard)
        waitForExpectations(timeout: 8)

        let camera = app.buttons["attachmentCamera"]
        let gallery = app.buttons["attachmentGallery"]
        for action in [camera, gallery, files] {
            XCTAssertTrue(action.isHittable)
            XCTAssertGreaterThanOrEqual(action.frame.height, 44)
            XCTAssertGreaterThanOrEqual(action.frame.minX, window.minX)
            XCTAssertLessThanOrEqual(action.frame.maxX, window.maxX)
        }
        XCTAssertLessThan(camera.frame.maxY, gallery.frame.minY)
        XCTAssertLessThan(gallery.frame.maxY, files.frame.minY)
        XCTAssertEqual(files.frame.maxY, bottom, accuracy: 3)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "attachment-menu-safe-edge"
        shot.lifetime = .keepAlways
        add(shot)

        app.buttons["Close attachment panel"].tap()
        XCTAssertTrue(attach.waitForExistence(timeout: 5))
        XCTAssertEqual(composer.value as? String, "Keep this draft")
    }

    func testFileCreationNeedsOptInAndCanCollapseWithoutSending() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "--ui-testing-native-send",
                                "--ui-testing-file-tools", "-AppleLanguages", "(en)"]
        app.launch()

        let attach = app.buttons["Attach images"]
        XCTAssertTrue(attach.waitForExistence(timeout: 10))
        let transcript = app.scrollViews["transcriptViewport"]
        let initialBottom = transcript.frame.maxY
        let active = app.buttons["Create files: On"]
        XCTAssertFalse(active.exists)
        attach.tap()
        let create = app.buttons["attachmentCreateFiles"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        XCTAssertLessThan(create.frame.maxY, app.buttons["attachmentFiles"].frame.minY)
        create.tap()
        let enable = app.buttons["Enable for next message"]
        XCTAssertTrue(enable.waitForExistence(timeout: 5))
        XCTAssertFalse(active.exists)
        enable.tap()
        XCTAssertTrue(active.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(active.frame.maxY, attach.frame.minY + 1)
        XCTAssertGreaterThanOrEqual(active.frame.minY, transcript.frame.maxY - 1)
        active.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: active)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(transcript.frame.maxY, initialBottom, accuracy: 3)
        XCTAssertFalse(app.buttons["Send message"].isEnabled)
    }

    func testModelSelectorBelowHeaderAndDraftCanGrow() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "--ui-testing-long-model", "-AppleLanguages", "(en)"]
        app.launch()

        let model = app.buttons["modelSelector"]
        XCTAssertTrue(model.waitForExistence(timeout: 10))
        XCTAssertTrue(model.label.contains("for compact composer layout"))
        let attach = app.buttons["Attach images"]
        let send = app.buttons["Send message"]
        XCTAssertGreaterThanOrEqual(model.frame.height, 43.99)
        let workspace = app.buttons["openWorkspace"]
        XCTAssertLessThanOrEqual(workspace.frame.maxY, model.frame.minY + 1)
        XCTAssertLessThanOrEqual(abs(workspace.frame.minX - model.frame.minX), 16)
        XCTAssertLessThan(model.frame.minX, app.windows.firstMatch.frame.midX)
        XCTAssertLessThan(model.frame.maxY, attach.frame.minY)
        XCTAssertEqual(attach.frame.midY, send.frame.midY, accuracy: 1)
        XCTAssertLessThan(attach.frame.maxX, send.frame.minX)
        XCTAssertEqual(app.buttons.matching(identifier: "modelSelector").count, 1)
        XCTAssertFalse(send.isEnabled)

        let field = app.textFields["messageInput"].firstMatch
        let composer = field.exists ? field : app.textViews["messageInput"].firstMatch
        XCTAssertLessThanOrEqual(attach.frame.maxX, composer.frame.minX + 1)
        XCTAssertLessThanOrEqual(composer.frame.maxX, send.frame.minX + 1)
        XCTAssertEqual(composer.frame.midY, attach.frame.midY, accuracy: 3)
        composer.tap()
        let keyboard = app.keyboards.firstMatch
        if !keyboard.waitForExistence(timeout: 3) { composer.tap() }
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        composer.typeText("First line")
        expectation(for: NSPredicate(format: "value == %@", "First line"), evaluatedWith: composer)
        waitForExpectations(timeout: 5)
        composer.typeText("\n")
        expectation(for: NSPredicate(format: "value == %@", "First line\n"), evaluatedWith: composer)
        waitForExpectations(timeout: 5)
        composer.typeText("Second line")
        expectation(for: NSPredicate(format: "value == %@", "First line\nSecond line"), evaluatedWith: composer)
        waitForExpectations(timeout: 5)
        XCTAssertLessThanOrEqual(send.frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "28-header-model-and-composer"
        shot.lifetime = .keepAlways
        add(shot)

        model.tap()
        let option = app.buttons["model-option-swift-fixture"]
        XCTAssertTrue(option.waitForExistence(timeout: 8))
        XCTAssertTrue(option.label.contains("for compact composer layout"))
    }

    func testEmptyChatReferenceLayout() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "-AppleLanguages", "(en)"]
        app.launch()

        let title = app.staticTexts["Nexus AI"]
        let model = app.buttons["modelSelector"]
        let connect = app.buttons["connectProvider"]
        let heading = app.staticTexts["Start a conversation"]
        let attach = app.buttons["Attach images"]
        let send = app.buttons["Send message"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        let window = app.windows.firstMatch.frame
        XCTAssertEqual(title.frame.midX, window.midX, accuracy: 2)
        XCTAssertLessThan(title.frame.maxY, model.frame.minY)
        XCTAssertLessThan(model.frame.width, window.width * 0.8)
        XCTAssertLessThan(model.frame.maxY, heading.frame.minY)
        XCTAssertLessThan(heading.frame.maxY, connect.frame.minY)
        XCTAssertLessThan(connect.frame.maxY, attach.frame.minY)
        XCTAssertEqual(attach.frame.midY, send.frame.midY, accuracy: 1)

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "chat-empty-reference"
        screenshot.lifetime = .keepAlways
        add(screenshot)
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
        transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.7)).tap()
        let dismissed = NSPredicate(format: "exists == false")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: dismissed, object: keyboard)], timeout: 8),
                       .completed, "A blank transcript tap should dismiss the keyboard")
        XCTAssertEqual(composer.value as? String, "Fixture native prompt")

        composer.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        app.buttons["Send message"].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: dismissed, object: keyboard)], timeout: 8),
                       .completed, "Sending a message should dismiss the keyboard")
        XCTAssertEqual(app.staticTexts.matching(identifier: "Fixture native prompt").count, 1)
        XCTAssertFalse(app.buttons["assistantMessageOptions"].exists)
    }

}
