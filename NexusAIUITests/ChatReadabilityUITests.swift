import XCTest

final class ChatReadabilityUITests: XCTestCase {
    func testRussianMathAndMixedPhotoBubble() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "--ui-testing-readability", "-AppleLanguages", "(en)"]
        app.launch()
        let transcript = app.scrollViews["transcriptViewport"]
        XCTAssertTrue(transcript.waitForExistence(timeout: 10))
        let landscape = app.buttons["Landscape sample"]
        let portrait = app.buttons["Portrait sample"]
        if !landscape.isHittable { transcript.swipeDown() }
        XCTAssertTrue(landscape.isHittable)
        XCTAssertTrue(portrait.exists)
        XCTAssertEqual(landscape.frame.width / max(1, landscape.frame.height), 2, accuracy: 0.06)
        XCTAssertGreaterThan(landscape.frame.width, 100)
        XCTAssertTrue(app.staticTexts["Реши"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "26-chat-russian-math-photos"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let conclusion = transcript.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Затем проверим ответ.")).firstMatch
        for _ in 0..<4 where !conclusion.isHittable { transcript.swipeUp() }
        XCTAssertTrue(conclusion.isHittable)
        let math = XCTAttachment(screenshot: app.screenshot())
        math.name = "27-chat-russian-equations"
        math.lifetime = .keepAlways
        add(math)
    }
}
