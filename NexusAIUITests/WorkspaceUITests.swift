import XCTest

final class WorkspaceUITests: XCTestCase {
    func testInstalledIconOnHomeScreen() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "-AppleLanguages", "(en)"]
        app.launch()
        XCUIDevice.shared.press(.home)
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let icon = home.icons["Nexus AI"].firstMatch
        for _ in 0..<3 {
            if icon.waitForExistence(timeout: 2), icon.isHittable {
                capture("21-home-screen-icon", in: home)
                return
            }
            home.swipeLeft()
        }
        throw XCTSkip("The simulator Home Screen did not expose the installed app icon.")
    }

    func testAttachmentMenuAndCustomPhotoPicker() throws {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "-AppleLanguages", "(en)"]
        app.launch()
        let attach = app.buttons["Attach images"]
        XCTAssertTrue(attach.waitForExistence(timeout: 8))
        let header = app.buttons["openWorkspace"]
        let originalHeader = header.frame
        attach.tap()
        allowPhotosIfPrompted(in: app)
        let photos = app.buttons["attachmentGallery"]
        XCTAssertTrue(photos.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["attachmentCamera"].exists)
        XCTAssertTrue(app.buttons["attachmentFiles"].exists)
        XCTAssertFalse(attach.isHittable)
        let recent = (1...4).map { app.buttons["Recent photo \($0)"] }
        guard recent[3].waitForExistence(timeout: 12) else {
            XCTFail("Expected four Photos assets after granting library access.")
            capture("19-frosted-attachment-panel", in: app)
            return
        }
        XCTAssertFalse(app.buttons["Recent photo 5"].exists)
        for index in 1..<recent.count {
            XCTAssertEqual(recent[index].frame.minY, recent[0].frame.minY, accuracy: 1)
            XCTAssertGreaterThan(recent[index].frame.minX, recent[index - 1].frame.maxX)
        }
        capture("19-frosted-attachment-panel", in: app)
        recent[2].tap()
        recent[0].tap()
        XCTAssertEqual(recent[2].value as? String, "Selection 1")
        XCTAssertEqual(recent[0].value as? String, "Selection 2")
        app.buttons["confirmRecentPhotos"].tap()
        let staged = app.buttons.matching(identifier: "Preview image")
        XCTAssertTrue(staged.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(staged.count, 2)
        XCTAssertEqual(header.frame, originalHeader)
        app.buttons["Remove image"].firstMatch.tap()
        app.buttons["Remove image"].firstMatch.tap()
        attach.tap()
        photos.tap()
        let close = app.buttons["Close photos"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["All Photos"].exists)
        let first = app.buttons["Photo 1"]
        let second = app.buttons["Photo 2"]
        let available = second.waitForExistence(timeout: 8)
        if available {
            app.buttons["Recent Photos"].tap()
            second.tap()
            first.tap()
            XCTAssertEqual(second.value as? String, "Selection 1")
            XCTAssertEqual(first.value as? String, "Selection 2")
            capture("16-nexus-photo-picker", in: app)
        }
        close.tap()
        XCTAssertTrue(attach.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Preview image"].exists)
        try XCTSkipUnless(available, "This simulator needs two seeded Photos assets and library access.")

        attach.tap()
        photos.tap()
        XCTAssertTrue(second.waitForExistence(timeout: 6))
        second.tap()
        first.tap()
        app.buttons["Add Photos (2)"].tap()
        let preview = app.buttons.matching(identifier: "Preview image")
        XCTAssertTrue(preview.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(preview.count, 2)
        capture("17-nexus-photo-attachments", in: app)
        app.buttons["Remove image"].firstMatch.tap()
        XCTAssertEqual(preview.count, 1)
    }

    func testCameraShowsUnavailableStateOnSimulator() {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "-AppleLanguages", "(en)"]
        app.launch()
        app.buttons["Attach images"].tap()
        allowPhotosIfPrompted(in: app)
        app.buttons["attachmentCamera"].tap()
        let status = app.staticTexts["cameraStatus"]
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.waitForExistence(timeout: 3), alert.buttons["OK"].exists { alert.buttons["OK"].tap() }
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Take photo"].isEnabled)
        XCTAssertFalse(app.sliders["cameraZoomSlider"].exists)
        capture("18-nexus-camera-unavailable", in: app)
        app.buttons["Close camera"].tap()
        XCTAssertTrue(app.buttons["Attach images"].exists)
        #endif
    }

    private func allowPhotosIfPrompted(in app: XCUIApplication) {
        let request = app.buttons["Allow photos"]
        guard request.waitForExistence(timeout: 3) else { return }
        request.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        _ = springboard.alerts.firstMatch.waitForExistence(timeout: 10)
        for title in ["Allow Full Access", "Allow Access to All Photos", "Allow"] {
            let appButton = app.buttons[title].firstMatch
            if appButton.exists { appButton.tap(); return }
            let button = springboard.buttons[title].firstMatch
            if button.exists { button.tap(); return }
        }
    }

    func testLargestTextKeepsComposerControlsReachable() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "--ui-testing-largest-text", "-AppleLanguages", "(en)"]
        app.launch()
        let field = app.textFields["messageInput"].firstMatch
        let composer = field.exists ? field : app.textViews["messageInput"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 8))
        composer.tap()
        composer.typeText("First line\nSecond line")
        app.buttons["composerScale"].tap()
        let slider = app.sliders["interfaceScaleSlider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 4))
        for percent in [50, 120] {
            selectInterfaceScale(percent, slider: slider, app: app)
            capture("14-largest-text-keyboard-\(percent)", in: app)
            let send = app.buttons["Send message"]
            let models = app.buttons["modelSelector"]
            XCTAssertTrue(app.keyboards.firstMatch.exists)
            XCTAssertTrue(models.isHittable)
            XCTAssertGreaterThanOrEqual(send.frame.minY, models.frame.maxY - 2)
            XCTAssertLessThanOrEqual(send.frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
            XCTAssertTrue((composer.value as? String)?.contains("Second line") == true)
        }
    }

    func testLongChatContentStaysAboveComposer() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "--ui-testing-chat-layout", "-AppleLanguages", "(en)"]
        app.launch()
        let transcript = app.scrollViews["transcriptViewport"].firstMatch
        XCTAssertTrue(transcript.waitForExistence(timeout: 10))
        let error = transcript.staticTexts["messageError"]
        XCTAssertTrue(error.waitForExistence(timeout: 6))
        XCTAssertEqual(error.label, "The provider rejected the image format.")
        let bubble = app.descendants(matching: .any)["userMessageBubble"].firstMatch
        if !bubble.isHittable { transcript.swipeDown() }
        XCTAssertTrue(bubble.exists)
        XCTAssertGreaterThanOrEqual(bubble.frame.minX, transcript.frame.minX - 1)
        XCTAssertLessThanOrEqual(bubble.frame.maxX, transcript.frame.maxX + 1)
        XCTAssertTrue(bubble.buttons["Layout sample"].exists)

        let field = app.textFields["messageInput"].firstMatch
        let composer = field.exists ? field : app.textViews["messageInput"].firstMatch
        XCTAssertLessThanOrEqual(transcript.frame.maxY, composer.frame.minY)
        capture("24-chat-long-content", in: app)
        composer.tap()
        composer.typeText("First line\nSecond line")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertLessThanOrEqual(transcript.frame.maxY, composer.frame.minY)
        XCTAssertLessThanOrEqual(app.buttons["Send message"].frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
        capture("25-chat-long-content-keyboard", in: app)
    }

    func testScaleAndKeyboardKeepDraft() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Streaming in Swift"].waitForExistence(timeout: 8))
        let field = app.textFields["messageInput"].firstMatch
        let composer = field.exists ? field : app.textViews["messageInput"].firstMatch
        composer.tap()
        composer.typeText("First line\nSecond line")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertTrue((composer.value as? String)?.contains("First line\nSecond line") == true)
        let transcript = app.scrollViews["transcriptViewport"].firstMatch
        XCTAssertTrue(transcript.exists)
        XCTAssertGreaterThanOrEqual(transcript.frame.minY, app.buttons["openWorkspace"].frame.maxY)
        XCTAssertLessThanOrEqual(transcript.frame.maxY, composer.frame.minY)
        let originalModel = app.buttons["modelSelector"].label
        capture("10-composer-native-keyboard", in: app)
        app.buttons["composerScale"].tap()
        let slider = app.sliders["interfaceScaleSlider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 4))
        for percent in [50, 70, 80, 100, 120] {
            selectInterfaceScale(percent, slider: slider, app: app)
            XCTAssertTrue(app.keyboards.firstMatch.exists)
            XCTAssertEqual(app.buttons["modelSelector"].label, originalModel)
            XCTAssertTrue((composer.value as? String)?.contains("Second line") == true)
            XCTAssertLessThanOrEqual(app.buttons["Send message"].frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
            for name in ["openWorkspace", "Attach images", "modelSelector", "Send message"] {
                let target = app.buttons[name].frame
                XCTAssertGreaterThanOrEqual(target.width, 44 - 0.01, "\(name) at \(percent)%")
                XCTAssertGreaterThanOrEqual(target.height, 44 - 0.01, "\(name) at \(percent)%")
            }
            capture("11-focused-scale-\(percent)", in: app)
        }
        selectInterfaceScale(50, slider: slider, app: app)
        app.buttons["openWorkspace"].tap()
        XCTAssertTrue(app.textFields["historySearch"].waitForExistence(timeout: 4))
        let drawer = app.descendants(matching: .any)["workspaceDrawer"].firstMatch
        XCTAssertTrue(drawer.exists)
        let window = app.windows.firstMatch.frame
        XCTAssertEqual(app.buttons["workspaceScrim"].frame.minX - window.minX, window.width * 0.56, accuracy: 3)
        XCTAssertGreaterThan(drawer.frame.height, window.height * 0.82)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        capture("12-sidebar-reference-with-chat", in: app)
        app.buttons["workspaceSettings"].tap()
        let settingsSlider = app.sliders["interfaceScaleSlider"]
        XCTAssertTrue(settingsSlider.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["interfaceScaleValue"].label, "50%")
        selectInterfaceScale(100, slider: settingsSlider, app: app)
        capture("13-interface-scale-settings", in: app)
    }

    private func selectInterfaceScale(_ percent: Int, slider: XCUIElement, app: XCUIApplication) {
        let value = app.staticTexts["interfaceScaleValue"]
        let position = Double(percent - 50) / 70
        let expected = "\(percent)%"
        if value.label != expected {
            slider.adjust(toNormalizedSliderPosition: position)
        }
        for _ in 0..<14 {
            guard let actual = Int(value.label.dropLast()), actual != percent else { break }
            app.buttons[actual < percent ? "increaseInterfaceScale" : "decreaseInterfaceScale"].tap()
        }
        XCTAssertEqual(value.label, expected)
    }

    func testGeminiCanSwitchBetweenAPIAndVPS() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "-AppleLanguages", "(en)"]
        app.launch()
        app.buttons["modelSelector"].tap()
        app.buttons["Gemini"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["modelRoute"].waitForExistence(timeout: 5))
        app.buttons["VPS"].tap()
        XCTAssertTrue(app.buttons["setupVPSFromModels"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["official-option-gemini"].exists)
        XCTAssertTrue(app.buttons["vps-model-Fast"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["vps-model-Instant"].exists)
        capture("40-gemini-vps", in: app)
        app.buttons["vps-model-Thinking"].tap()
        XCTAssertTrue(app.buttons["modelSelector"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["modelSelector"].label.contains("Thinking"))
        app.buttons["modelSelector"].tap()
        XCTAssertTrue(app.buttons["vps-model-Thinking"].waitForExistence(timeout: 5))

        app.buttons["API"].tap()
        XCTAssertTrue(app.buttons["model-option-gemini-fixture"].waitForExistence(timeout: 5))
        app.buttons["ChatGPT"].tap()
        app.buttons["VPS"].tap()
        let setup = app.buttons["setupVPSFromModels"]
        XCTAssertTrue(setup.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["vps-model-auto"].waitForExistence(timeout: 5))
        capture("41-chatgpt-vps", in: app)
        setup.tap()
        XCTAssertTrue(app.buttons["Import connection file"].waitForExistence(timeout: 5))
        capture("42-vps-settings", in: app)
    }

    func testWorkspaceSidebarReferenceWithChat() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "-AppleLanguages", "(en)"]
        app.launch()
        let transcript = app.scrollViews["transcriptViewport"]
        XCTAssertTrue(transcript.waitForExistence(timeout: 8))
        let originalFrame = transcript.frame
        let toggle = app.buttons["openWorkspace"]
        toggle.tap()
        let drawer = app.descendants(matching: .any)["workspaceDrawer"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["workspaceScrim"].frame.minX - app.windows.firstMatch.frame.minX, app.windows.firstMatch.frame.width * 0.56, accuracy: 3)
        capture("22-sidebar-reference-with-chat", in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.45)).tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 4))
        XCTAssertEqual(transcript.frame, originalFrame)
    }

    func testWorkspaceSwipeOpensClosesAndReturnsAfterShortDrag() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "--ui-testing-chat-layout", "-AppleLanguages", "(en)"]
        app.launch()

        let transcript = app.scrollViews["transcriptViewport"]
        XCTAssertTrue(transcript.waitForExistence(timeout: 10))
        let originalFrame = transcript.frame
        let drawer = app.descendants(matching: .any)["workspaceDrawer"].firstMatch
        let window = app.windows.firstMatch
        func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
            window.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
        }

        transcript.swipeUp()
        XCTAssertFalse(drawer.isHittable)

        func assertChatSettles() {
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard transcript.exists else { return false }
                let frame = transcript.frame
                return abs(frame.minX - originalFrame.minX) <= 0.1 && frame.size == originalFrame.size
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
        }

        // A vertical movement that starts at the edge must leave navigation closed.
        point(0.02, 0.72).press(forDuration: 0.05, thenDragTo: point(0.04, 0.36),
                                withVelocity: .slow, thenHoldForDuration: 0.15)
        XCTAssertFalse(drawer.isHittable)

        point(0.02, 0.56).press(forDuration: 0.05, thenDragTo: point(0.15, 0.56),
                                withVelocity: .slow, thenHoldForDuration: 0.3)
        assertChatSettles()
        XCTAssertFalse(drawer.isHittable)

        point(0.02, 0.56).press(forDuration: 0.05, thenDragTo: point(0.70, 0.56))
        let close = app.buttons["Close workspace"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(close.isHittable)
        capture("32-workspace-pushed-by-edge-swipe", in: app)

        point(0.88, 0.56).press(forDuration: 0.05, thenDragTo: point(0.28, 0.56))
        XCTAssertTrue(app.buttons["openWorkspace"].waitForExistence(timeout: 5))
        assertChatSettles()
        XCTAssertTrue(app.staticTexts["Streaming in Swift"].exists)
    }

    func testLongWorkspaceHistoryScrollsWithFixedControls() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-long-history", "-AppleLanguages", "(en)"]
        app.launch()
        let open = app.buttons["openWorkspace"]
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        open.tap()
        let window = app.windows.firstMatch
        let settings = app.buttons["workspaceSettings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 4))
        let initialBottomGap = window.frame.maxY - settings.frame.maxY
        XCTAssertGreaterThanOrEqual(initialBottomGap, 0)
        XCTAssertLessThanOrEqual(initialBottomGap, 50)
        let newest = app.staticTexts["Fixture session 24"]
        XCTAssertTrue(newest.waitForExistence(timeout: 4))
        newest.tap()
        XCTAssertTrue(app.staticTexts["Fixture session 24"].waitForExistence(timeout: 4))
        open.tap()
        let search = app.textFields["historySearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        search.tap()
        search.typeText("Fixture")
        let history = app.scrollViews["workspaceHistory"]
        XCTAssertTrue(history.waitForExistence(timeout: 4))
        let last = app.staticTexts["Fixture session 1"]
        for _ in 0..<12 where !last.isHittable { history.swipeUp() }
        XCTAssertTrue(last.isHittable)
        XCTAssertTrue(app.buttons["workspaceNewConversation"].isHittable)
        XCTAssertTrue(app.buttons["workspaceSettings"].isHittable)
        last.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Fixture session 1"].waitForExistence(timeout: 4))
    }

    func testChatSettingsPreviewsAndSelectsPreset() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "-AppleLanguages", "(en)"]
        app.launch()
        let settings = app.buttons["chatSettings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        let preset = app.buttons["Concise"]
        XCTAssertTrue(preset.waitForExistence(timeout: 4))
        preset.tap()
        let use = app.buttons["Use preset"]
        XCTAssertTrue(use.waitForExistence(timeout: 4))
        use.tap()
        XCTAssertTrue(preset.isSelected)
        capture("23-chat-settings", in: app)
    }

    func testWorkspaceDrawerSearchAndSettings() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Start a conversation"].waitForExistence(timeout: 8))
        capture("01-workspace", in: app)
        let message = app.textFields["messageInput"].firstMatch
        let composer = message.exists ? message : app.textViews["messageInput"].firstMatch
        XCTAssertTrue(composer.exists)
        XCTAssertGreaterThanOrEqual(app.buttons["Attach images"].frame.height, 44)
        XCTAssertGreaterThanOrEqual(app.buttons["modelSelector"].frame.height, 44)
        capture("20-compact-composer", in: app)
        composer.tap()
        composer.typeText("Draft")
        capture("02-keyboard", in: app)
        app.buttons["openWorkspace"].tap()
        XCTAssertTrue(app.textFields["historySearch"].waitForExistence(timeout: 4))
        let drawer = app.descendants(matching: .any)["workspaceDrawer"].firstMatch
        XCTAssertEqual(app.buttons["workspaceScrim"].frame.minX - app.windows.firstMatch.frame.minX, app.windows.firstMatch.frame.width * 0.56, accuracy: 3)
        let newConversation = app.buttons["workspaceNewConversation"]
        let newProject = app.buttons["newProject"]
        let search = app.textFields["historySearch"]
        let settings = app.buttons["workspaceSettings"]
        XCTAssertEqual(newConversation.frame.midY, newProject.frame.midY, accuracy: 3)
        XCTAssertLessThan(newConversation.frame.maxX, newProject.frame.minX)
        XCTAssertLessThan(newConversation.frame.maxY, search.frame.minY)
        XCTAssertGreaterThan(settings.frame.minY, drawer.frame.minY + drawer.frame.height * 0.75)
        capture("03-sidebar-reference", in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.45)).tap()
        XCTAssertTrue(app.buttons["openWorkspace"].waitForExistence(timeout: 4))
        app.buttons["openWorkspace"].tap()
        XCTAssertTrue(drawer.waitForExistence(timeout: 4))
        let close = app.buttons["Close workspace"]
        close.tap()
        XCTAssertTrue(app.buttons["openWorkspace"].waitForExistence(timeout: 4))
        app.buttons["openWorkspace"].tap()
        XCTAssertTrue(app.textFields["historySearch"].waitForExistence(timeout: 4))
        app.textFields["historySearch"].tap()
        app.textFields["historySearch"].typeText("nothing")
        let empty = app.staticTexts["historyEmpty"]
        XCTAssertTrue(empty.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(empty.label, "No results")
        app.buttons["workspaceSettings"].tap()
        XCTAssertTrue(app.staticTexts["Settings"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Default provider"].exists)
        capture("04-settings", in: app)
        let haptics = app.buttons["Haptics"]
        XCTAssertEqual(haptics.value as? String, "On")
        haptics.tap()
        XCTAssertEqual(haptics.value as? String, "Off")
        app.buttons["provider-openAI"].tap()
        XCTAssertTrue(app.secureTextFields["API key"].waitForExistence(timeout: 4))
        capture("05-provider", in: app)
        app.buttons["Done"].firstMatch.tap()
        let appearance = app.buttons["Appearance"]
        XCTAssertTrue(appearance.waitForExistence(timeout: 4))
        appearance.tap()
        app.buttons["Light"].tap()
        XCTAssertEqual(appearance.value as? String, "Light")
        capture("08-light-settings", in: app)
    }

    func testCanCreateAndBrowseProject() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Start a conversation"].waitForExistence(timeout: 12))
        let open = app.buttons["openWorkspace"]
        let drawer = app.descendants(matching: .any)["workspaceDrawer"].firstMatch
        open.tap()
        if !drawer.waitForExistence(timeout: 6), open.isHittable { open.tap() }
        XCTAssertTrue(drawer.waitForExistence(timeout: 6))
        tapTrailingDrawerButton(app.buttons["newProject"], in: app)
        let name = app.textFields["editorName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8), app.debugDescription)
        name.tap()
        name.typeText("Field notes")
        app.buttons["editorSave"].tap()
        XCTAssertTrue(app.buttons["Field notes"].waitForExistence(timeout: 4))
    }

    func testInlineAssistantResponseHasNoMenuOrArtifactControls() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Streaming in Swift"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["assistantMessageOptions"].exists)
        XCTAssertFalse(app.buttons["artifacts"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Open Markdown")).firstMatch.exists)
        XCTAssertFalse(app.buttons["artifactRow"].exists)
        app.buttons["agentMode"].tap()
        XCTAssertTrue(app.buttons["agentMode"].isSelected)
    }

    func testGlassTranscriptAndModelSelector() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Streaming in Swift"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Show me how to store a partial response in Swift."].exists)
        XCTAssertFalse(app.staticTexts["OpenAI API key · API billing"].exists)
        XCTAssertFalse(app.staticTexts["Sends chat history and supported images to OpenAI"].exists)
        XCTAssertFalse(app.scrollViews["transcriptViewport"].staticTexts["Swift example"].exists)
        capture("06-transcript", in: app)
        app.buttons["modelSelector"].tap()
        XCTAssertTrue(app.staticTexts["Models"].waitForExistence(timeout: 4))
        app.buttons["Gemini"].tap()
        let gemini = app.buttons["model-option-gemini-fixture"]
        XCTAssertTrue(gemini.waitForExistence(timeout: 5))
        capture("07-models", in: app)
        gemini.tap()
        XCTAssertTrue(app.staticTexts["Streaming in Swift"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["modelSelector"].label.contains("Gemini example"))
    }

    func testGlassConversationMenuArchivesAndRestoresHistory() {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-testing", "--ui-testing-chat", "-AppleLanguages", "(en)"]
        app.launch()
        app.buttons["openWorkspace"].tap()
        let menu = app.buttons["Conversation options"]
        tapTrailingDrawerButton(menu, in: app)
        let archive = app.buttons["Archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 5))
        capture("09-conversation-menu", in: app)
        archive.tap()
        let empty = app.staticTexts["historyEmpty"]
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        XCTAssertEqual(empty.label, "No conversations")
        app.buttons["Show archived history"].tap()
        menu.tap()
        app.buttons["Restore"].tap()
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        app.buttons["Show active history"].tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func tapTrailingDrawerButton(_ button: XCUIElement, in app: XCUIApplication) {
        let drawer = app.descendants(matching: .any)["workspaceDrawer"].firstMatch
        let positioned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            drawer.exists && button.exists && button.isHittable && button.frame.midX > drawer.frame.midX
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [positioned], timeout: 5), .completed, app.debugDescription)
        button.tap()
    }
}
