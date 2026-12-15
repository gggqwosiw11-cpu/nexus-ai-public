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
        let appearance = app.buttons["Appearance"]
        XCTAssertTrue(appearance.isHittable)
        XCTAssertFalse((appearance.value as? String ?? "").isEmpty)
        XCTAssertGreaterThanOrEqual(appearance.frame.minX, content.frame.minX - 1)
        XCTAssertLessThanOrEqual(appearance.frame.maxX, content.frame.maxX + 1)
        screenshot("30-settings-large-text", app)
        let provider = app.buttons["provider-openAI"]
        for _ in 0..<10 where !provider.isHittable { content.swipeUp(velocity: .slow) }
        XCTAssertTrue(provider.isHittable)
        XCTAssertGreaterThanOrEqual(provider.frame.minX, content.frame.minX - 1)
        XCTAssertLessThanOrEqual(provider.frame.maxX, content.frame.maxX + 1)
        screenshot("settings-provider-status-large-text", app)
        provider.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 6))
        screenshot("31-provider-large-text", app)
    }

    func testRepeatedColdLaunchesReachChat() {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)"]
        for attempt in 1...2 {
            let start = ProcessInfo.processInfo.systemUptime
            app.launch()
            XCTAssertTrue(app.buttons["openWorkspace"].waitForExistence(timeout: 12))
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let timing = XCTAttachment(string: String(format: "Launch to workspace: %.3f s", elapsed))
            timing.name = "Cold launch \(attempt)"
            timing.lifetime = .keepAlways
            add(timing)
            app.terminate()
        }
    }

    func testSettingsNavigationDoesNotOverlapFormsAtMaximumScale() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "--ui-testing-largest-text",
                                "-AppleLanguages", "(en)"]
        app.launch()

        let workspace = app.buttons["openWorkspace"]
        guard workspace.waitForExistence(timeout: 12) else { return XCTFail("Workspace did not open") }
        workspace.tap()
        app.buttons["workspaceSettings"].tap()
        let settings = app.scrollViews["settingsContent"]
        guard settings.waitForExistence(timeout: 8) else { return XCTFail("Settings did not open") }

        let increase = settings.buttons["increaseInterfaceScale"]
        for _ in 0..<4 where increase.isEnabled { increase.tap() }
        XCTAssertEqual(settings.staticTexts["interfaceScaleValue"].label, "120%")
        let done = app.buttons["Done"].firstMatch
        let fixedHeader = done.frame
        XCTAssertTrue(done.isHittable)
        XCTAssertGreaterThanOrEqual(settings.frame.minY, fixedHeader.maxY - 1)

        let vps = settings.buttons["openVPSSettings"]
        for _ in 0..<10 where !vps.isHittable { settings.swipeUp(velocity: .slow) }
        guard vps.isHittable else { return XCTFail("Personal VPS row is not reachable") }
        XCTAssertEqual(done.frame.minY, fixedHeader.minY, accuracy: 1)
        XCTAssertGreaterThanOrEqual(vps.frame.minX, settings.frame.minX)
        XCTAssertLessThanOrEqual(vps.frame.maxX, settings.frame.maxX)
        screenshot("settings-header-while-scrolling", app)
        vps.tap()

        let form = app.scrollViews["vpsSettingsContent"]
        guard form.waitForExistence(timeout: 6) else { return XCTFail("VPS settings did not open") }
        XCTAssertGreaterThanOrEqual(form.frame.minY, done.frame.maxY - 1)
        let importFile = form.buttons["Import connection file"]
        let paste = form.descendants(matching: .any)["pasteVPSConnection"].firstMatch
        XCTAssertTrue(importFile.isHittable)
        XCTAssertTrue(paste.exists)
        for control in [importFile, paste] {
            XCTAssertGreaterThan(control.frame.width, 0)
            XCTAssertGreaterThanOrEqual(control.frame.minX, form.frame.minX)
            XCTAssertLessThanOrEqual(control.frame.maxX, form.frame.maxX)
        }
        screenshot("settings-vps-maximum-scale", app)
    }

    func testThemeSwitchUpdatesWorkspaceWithoutRelaunch() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "-AppleLanguages", "(en)"]
        app.launch()

        let header = app.buttons["openWorkspace"]
        XCTAssertTrue(header.waitForExistence(timeout: 8))
        for theme in ["Light", "Dark"] {
            header.tap()
            app.buttons["workspaceSettings"].tap()
            app.buttons["Appearance"].tap()
            app.buttons[theme].tap()
            XCTAssertEqual(app.buttons["Appearance"].value as? String, theme)
            screenshot("settings-\(theme)", app)
            app.buttons["Done"].tap()
            XCTAssertTrue(app.buttons["modelSelector"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["assistantMessageOptions"].exists)
            screenshot("chat-\(theme)", app)
            header.tap()
            let close = app.buttons["Close workspace"]
            XCTAssertTrue(close.waitForExistence(timeout: 4))
            screenshot("workspace-\(theme)", app)
            close.tap()
        }
    }

    private func screenshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
