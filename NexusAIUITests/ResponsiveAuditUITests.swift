import XCTest

final class ResponsiveAuditUITests: XCTestCase {
    func testLargestTextKeepsWorkspaceAndSettingsNavigationReachable() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "--ui-testing-largest-text", "-AppleLanguages", "(en)"]
        app.launch()

        let workspace = app.buttons["openWorkspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 12))
        workspace.tap()
        let settings = app.buttons["workspaceSettings"]
        let newChat = app.buttons["workspaceNewConversation"]
        let newProject = app.buttons["newProject"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertEqual(settings.label, "Settings")
        XCTAssertTrue(settings.isHittable)
        XCTAssertGreaterThanOrEqual(settings.frame.height, 43.99)
        XCTAssertLessThanOrEqual(newChat.frame.maxX, newProject.frame.minX + 0.5)
        screenshot("29-workspace-large-text", app)

        settings.tap()
        let content = app.scrollViews["settingsContent"]
        XCTAssertTrue(content.waitForExistence(timeout: 8))
        XCTAssertTrue(content.sliders["interfaceScaleSlider"].exists)
        screenshot("30-settings-large-text", app)
        let provider = app.buttons["provider-openAI"]
        for _ in 0..<7 where !provider.isHittable { content.swipeUp() }
        XCTAssertTrue(provider.isHittable)
        provider.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 6))
        screenshot("31-provider-large-text", app)
    }

    func testRepeatedColdLaunchesReachChat() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "-AppleLanguages", "(en)"]
        for _ in 0..<2 {
            app.launch()
            XCTAssertTrue(app.buttons["openWorkspace"].waitForExistence(timeout: 12))
            app.terminate()
        }
    }

    private func screenshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
