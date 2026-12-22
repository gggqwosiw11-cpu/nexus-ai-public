import XCTest
import UIKit

final class ChatMotionUITests: XCTestCase {
    private func launch(_ flags: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "--ui-testing-native-send",
                                "-AppleLanguages", "(en)"] + flags
        app.launch()
        XCTAssertTrue(app.scrollViews["transcriptViewport"].waitForExistence(timeout: 35))
        return app
    }

    private func visible(_ text: String, in app: XCUIApplication) -> XCUIElement {
        let cell = app.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch
        let condition = NSPredicate { _, _ in cell.exists && cell.isHittable }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: condition, object: cell)], timeout: 30),
                       .completed, "Expected visible text \(text)")
        return cell
    }

    private func input(_ app: XCUIApplication) -> XCUIElement {
        let field = app.textFields["messageInput"].firstMatch
        return field.exists ? field : app.textViews["messageInput"].firstMatch
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let photo = XCTAttachment(screenshot: app.screenshot())
        photo.name = name
        photo.lifetime = .keepAlways
        add(photo)
    }

    func testWideTablesAndLongCellsOpenAtEndAboveKeyboard() {
        let app = launch("--ui-testing-table-history", "--ui-testing-light-chat")
        let view = app.scrollViews["transcriptViewport"]
        let last = visible("Final cell", in: app)
        let long = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'A long explanation'")).firstMatch
        XCTAssertTrue(long.waitForExistence(timeout: 6))
        XCTAssertGreaterThan(long.frame.height, 30)
        for cell in [last, long] {
            XCTAssertGreaterThanOrEqual(cell.frame.minX, view.frame.minX)
            XCTAssertLessThanOrEqual(cell.frame.maxX, view.frame.maxX)
        }
        capture("50-tables", app)
        let editor = input(app)
        editor.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 6))
        editor.typeText("line one\nline two")
        _ = visible("Final cell", in: app)
        XCTAssertLessThanOrEqual(last.frame.maxY, view.frame.maxY + 1)
        XCTAssertLessThanOrEqual(view.frame.maxY, editor.frame.minY + 1)
        XCTAssertLessThanOrEqual(editor.frame.maxY, keyboard.frame.minY + 1)
        capture("51-keyboard", app)
        app.buttons["Send message"].tap()
        let hidden = NSPredicate { _, _ in !keyboard.exists || !keyboard.isHittable }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: hidden, object: keyboard)], timeout: 8), .completed)
    }

    func testRepeatedSendsFollowStreamAfterManualHistoryScroll() {
        let app = launch("--ui-testing-table-history", "--ui-testing-long-stream")
        _ = visible("Final cell", in: app)
        app.scrollViews["transcriptViewport"].swipeDown()
        for prompt in ["one", "two"] {
            let editor = input(app)
            let keyboard = app.keyboards.firstMatch
            editor.tap()
            if !keyboard.waitForExistence(timeout: 5) { editor.tap() }
            XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
            editor.typeText(prompt)
            let send = app.buttons["Send message"]
            let ready = NSPredicate { _, _ in
                editor.value as? String == prompt && send.exists && send.isHittable && send.isEnabled
            }
            guard XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: editor)], timeout: 15) == .completed else {
                capture("draft-not-ready", app)
                return XCTFail("Composer did not accept the complete prompt")
            }
            send.tap()
            let end = visible("Response \(prompt) row 32", in: app)
            XCTAssertLessThanOrEqual(end.frame.maxY, editor.frame.minY + 1)
        }
        capture("52-stream-end", app)
    }

    func testPieChartLight() {
        let app = launch("--ui-testing-pie", "--ui-testing-light-chat")
        let chart = app.descendants(matching: .any)["chatPlot"].firstMatch
        XCTAssertTrue(chart.waitForExistence(timeout: 15))
        XCTAssertLessThanOrEqual(chart.frame.maxX, app.frame.maxX)
        capture("57-pie", app)
    }

    func testInlineChart() {
        let app = launch("--ui-testing-plot")
        let plot = app.descendants(matching: .any)["chatPlot"].firstMatch
        XCTAssertTrue(plot.waitForExistence(timeout: 15))
        XCTAssertLessThanOrEqual(plot.frame.maxX, app.frame.maxX)
        XCTAssertGreaterThanOrEqual(plot.frame.minX, 0)
        XCTAssertTrue(app.staticTexts["Pressure and volume"].exists)
        XCTAssertTrue(app.buttons["sharePlotPNG"].exists)
        capture("56-chart", app)
    }

    func testTallRepliesRemainVisibleWhileReadingBack() throws {
        let app = launch("--ui-testing-tall-replies")
        let view = app.scrollViews["transcriptViewport"]
        _ = visible("Checkpoint 4.9", in: app)
        let viewport = view.frame
        var lastSample: [UInt8]?
        for _ in 0..<4 {
            view.swipeDown()
            // Check actual pixels in the transcript. Exclude chrome and the jump button.
            let screenshot = XCUIScreen.main.screenshot().image
            let region = viewport.insetBy(dx: 30, dy: 45).applying(
                CGAffineTransform(scaleX: screenshot.scale, y: screenshot.scale))
            let crop = try XCTUnwrap(screenshot.cgImage?.cropping(to: region))
            var sample = [UInt8](repeating: 0, count: 160 * 200)
            try sample.withUnsafeMutableBytes { pixels in
                let context = try XCTUnwrap(CGContext(data: pixels.baseAddress, width: 160, height: 200,
                    bitsPerComponent: 8, bytesPerRow: 160, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
                context.draw(crop, in: CGRect(x: 0, y: 0, width: 160, height: 200))
            }
            XCTAssertGreaterThan(sample.filter { $0 > 115 }.count, 80, "Blank transcript after scrolling")
            if let lastSample { XCTAssertFalse(sample == lastSample, "Transcript did not move") }
            lastSample = sample
        }
        capture("55-tall-replies", app)
        app.buttons["Jump to latest message"].tap()
        _ = visible("Checkpoint 4.9", in: app)
    }

    func testJumpBackToLatestInLongHistory() {
        let app = launch("--ui-testing-table-history", "--ui-testing-deep-history")
        _ = visible("Final cell", in: app)
        let transcript = app.scrollViews["transcriptViewport"]
        transcript.swipeDown()
        transcript.swipeDown()
        let jump = app.buttons["Jump to latest message"]
        XCTAssertTrue(jump.waitForExistence(timeout: 8))
        jump.tap()
        let last = visible("Final cell", in: app)
        XCTAssertLessThanOrEqual(last.frame.maxY, transcript.frame.maxY + 1)
    }

    func testReadingStartsInsideLatestReplyAndCanBeDisabled() {
        let app = launch("--ui-testing-long-stream", "--ui-testing-loop")
        let editor = input(app)
        editor.tap()
        let keyboard = app.keyboards.firstMatch
        if !keyboard.waitForExistence(timeout: 5) { editor.tap() }
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
        editor.typeText("loop")
        app.buttons["Send message"].tap()
        let end = app.staticTexts.matching(NSPredicate(format: "label == 'Response loop row 32'")).firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 35))
        let row = app.staticTexts.matching(NSPredicate(format: "label == 'Response loop row 5'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let viewport = app.scrollViews["transcriptViewport"].frame
        XCTAssertLessThan(row.frame.minY, viewport.maxY)
        XCTAssertGreaterThan(end.frame.maxY, viewport.minY)
        let initialY = row.frame.minY
        let moves = NSPredicate { _, _ in row.frame.minY < initialY - 5 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: moves, object: row)], timeout: 6), .completed)
        XCTAssertFalse(app.staticTexts["loop"].isHittable)
        // The transcript is continuously moving. Capture the display directly
        // so XCTest need not wait for a stable application accessibility tree.
        let reading = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        reading.name = "53-loop"
        reading.lifetime = .keepAlways
        add(reading)
        app.buttons["chatSettings"].tap()
        let toggle = app.buttons["autoScrollReply"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 6))
        let speed = app.sliders["autoScrollSpeed"]
        XCTAssertTrue(speed.waitForExistence(timeout: 8))
        speed.adjust(toNormalizedSliderPosition: 0.75)
        let passes = app.steppers["autoScrollPasses"]
        XCTAssertTrue(passes.waitForExistence(timeout: 8))
        passes.buttons.element(boundBy: 1).tap()
        XCTAssertEqual(toggle.value as? String, "On")
        capture("54-settings", app)
        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "Off")
        app.buttons["Done"].tap()
        _ = visible("Response loop row 32", in: app)
    }
}
