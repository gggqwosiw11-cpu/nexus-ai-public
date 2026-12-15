import XCTest

final class MediaPolishUITests: XCTestCase {
    func testBothMessageRolesUseTheTranscriptWithoutActionMenus() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "-AppleLanguages", "(en)"]
        app.launch()

        let transcript = app.scrollViews["transcriptViewport"]
        XCTAssertTrue(transcript.waitForExistence(timeout: 10))
        let bubble = transcript.descendants(matching: .any)["userMessageBubble"].firstMatch
        if !bubble.isHittable { transcript.swipeDown() }
        XCTAssertTrue(bubble.isHittable)
        XCTAssertTrue(transcript.staticTexts["Assistant"].exists)
        XCTAssertFalse(transcript.buttons["Message options"].exists)
        XCTAssertFalse(transcript.buttons["assistantMessageOptions"].exists)
        // The text may be inset within the bubble. An additional button slot must not remain.
        let trailingGap = transcript.frame.maxX - bubble.frame.maxX
        XCTAssertGreaterThanOrEqual(trailingGap, -1)
        XCTAssertLessThanOrEqual(trailingGap, 36)
    }

    func testRemoveAndSendFilesThenOpenGeneratedImageAndDocument() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "--ui-testing-native-send",
                                "--ui-testing-staged-files", "-AppleLanguages", "(en)"]
        app.launch()

        let elements = app.descendants(matching: .any)
        let staged = elements["composerFileCard"].firstMatch
        XCTAssertTrue(staged.waitForExistence(timeout: 10))
        let remove = app.buttons.matching(NSPredicate(format: "label == %@", "Remove file"))
        // Target the specific file by its accessibility value. The second
        // remove control can start outside the horizontal viewport.
        let discard = remove.matching(NSPredicate(format: "value == %@", "Discard.md")).firstMatch
        guard discard.waitForExistence(timeout: 6), discard.isHittable else {
            return XCTFail("The first file's remove button is not reachable")
        }
        XCTAssertGreaterThanOrEqual(discard.frame.width, 43.99)
        XCTAssertGreaterThanOrEqual(discard.frame.height, 43.99)
        discard.tap()
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: discard)
        guard XCTWaiter.wait(for: [removed], timeout: 5) == .completed else {
            capture("file-remove-button-did-not-clear-draft", in: app)
            return XCTFail("One tap on Remove file must remove Discard.md")
        }
        XCTAssertEqual(remove.count, 1)
        XCTAssertTrue(remove.firstMatch.isHittable)
        XCTAssertTrue((remove.firstMatch.value as? String)?.hasSuffix("revision-03.csv") == true)
        let send = app.buttons["Send message"]
        XCTAssertTrue(send.isEnabled)
        XCTAssertLessThanOrEqual(staged.frame.maxY, send.frame.minY + 1)
        capture("staged-long-filename", in: app)
        send.tap()

        // The DEBUG provider only emits these two outputs if the correct file was delivered.
        let generated = elements["generatedFileCard"].firstMatch
        XCTAssertTrue(generated.waitForExistence(timeout: 10))
        XCTAssertFalse(staged.exists)
        XCTAssertEqual(remove.count, 0)
        let transcript = app.scrollViews["transcriptViewport"]
        let sent = elements["messageFileCard"].firstMatch
        let image = elements["generatedImage"].firstMatch
        for item in [sent, image, generated] {
            XCTAssertTrue(item.exists)
            XCTAssertGreaterThanOrEqual(item.frame.minX, transcript.frame.minX - 1)
            XCTAssertLessThanOrEqual(item.frame.maxX, transcript.frame.maxX + 1)
        }
        XCTAssertFalse(transcript.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "CSV_BODY_ONLY")).firstMatch.exists)
        XCTAssertFalse(transcript.buttons["Message options"].exists)
        let loaded = NSPredicate { object, _ in
            // The loading placeholder is only 120 points wide.
            guard let element = object as? XCUIElement, element.exists else { return false }
            return element.frame.width > 145
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: loaded, object: image)], timeout: 5), .completed)
        XCTAssertEqual(image.frame.width / max(1, image.frame.height), 2, accuracy: 0.06)
        capture("sent-and-generated-attachments", in: app)
        image.tap()
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["Save to Photos"].waitForExistence(timeout: 6))
        capture("generated-image-viewer", in: app)
        done.tap()
        XCTAssertTrue(generated.waitForExistence(timeout: 6))

        app.buttons["Result.csv"].tap()
        XCTAssertTrue(done.waitForExistence(timeout: 6))
        XCTAssertTrue(elements["shareMedia"].firstMatch.waitForExistence(timeout: 6))
        capture("generated-document-preview", in: app)
        done.tap()
        XCTAssertTrue(generated.waitForExistence(timeout: 6))
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
