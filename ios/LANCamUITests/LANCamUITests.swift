import XCTest

final class LANCamUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testBundledPrivacyAndLicensesCanBeReadWithoutNetwork() throws {
        let app = XCUIApplication()
        app.launch()
        openPage("设置", id: "settings-page", in: app)
        for (buttonID, expectedText) in [("privacy-notice", "LANCam 隐私说明"),
                                          ("open-source-licenses", "MIT License")] {
            let button = app.buttons[buttonID].firstMatch
            for _ in 0..<20 {
                if button.exists && button.isHittable { break }
                scrollForward(app)
            }
            XCTAssertTrue(button.isHittable)
            button.tap()
            let content = app.textViews["legal-content"].firstMatch
            XCTAssertTrue(content.waitForExistence(timeout: 5))
            XCTAssertTrue((content.value as? String ?? "").contains(expectedText))
            app.buttons["legal-done"].firstMatch.tap()
        }
    }

    @MainActor
    func testAlipanSelectionUsesLoginAndFolderControlsWithoutPasswordEntry() throws {
        let app = XCUIApplication()
        app.launch()
        openPage("设置", id: "settings-page", in: app)
        app.buttons["upload-destination"].firstMatch.tap()
        app.buttons["阿里云盘"].firstMatch.tap()
        XCTAssertTrue(app.buttons["alipan-login"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["alipan-folder"].firstMatch.exists)
        XCTAssertFalse(app.buttons["alipan-folder"].firstMatch.isEnabled)
        XCTAssertFalse(app.textFields["server-url"].firstMatch.exists)
        XCTAssertFalse(app.secureTextFields["receiver-token"].firstMatch.exists)
        XCTAssertFalse(app.secureTextFields["webdav-password"].firstMatch.exists)
    }

    @MainActor
    func testSFTPSelectionShowsPasswordAndHostTrustControls() throws {
        let app = XCUIApplication()
        app.launch()
        openPage("设置", id: "settings-page", in: app)
        let destination = app.buttons["upload-destination"].firstMatch
        XCTAssertTrue(destination.waitForExistence(timeout: 10))
        destination.tap()
        app.buttons["SFTP / SSH"].firstMatch.tap()
        XCTAssertTrue(app.textFields["sftp-username"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.secureTextFields["sftp-password"].firstMatch.exists)
        XCTAssertFalse(app.secureTextFields["receiver-token"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["sftp-host-fingerprint"].firstMatch.exists)
        XCTAssertFalse(app.buttons["sftp-forget-host"].firstMatch.isEnabled)
        XCTAssertTrue(destination.label.contains("SFTP"))
    }

    @MainActor
    func testWebDAVSelectionShowsNativeCredentialFields() throws {
        let app = XCUIApplication()
        app.launch()
        openPage("设置", id: "settings-page", in: app)
        let destination = app.buttons["upload-destination"].firstMatch
        XCTAssertTrue(destination.waitForExistence(timeout: 10))
        destination.tap()
        app.buttons["WebDAV / NAS"].firstMatch.tap()
        XCTAssertTrue(app.textFields["webdav-username"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.secureTextFields["webdav-password"].firstMatch.exists)
        XCTAssertFalse(app.secureTextFields["receiver-token"].firstMatch.exists)
        XCTAssertTrue(destination.label.contains("WebDAV"))
    }

    @MainActor
    func testSMBSelectionShowsNativeCredentialFields() throws {
        let app = XCUIApplication()
        app.launch()
        openPage("设置", id: "settings-page", in: app)
        app.buttons["upload-destination"].firstMatch.tap()
        app.buttons["SMB / 电脑共享"].firstMatch.tap()
        XCTAssertTrue(app.textFields["smb-username"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.secureTextFields["smb-password"].firstMatch.exists)
        XCTAssertFalse(app.secureTextFields["receiver-token"].firstMatch.exists)
        let domain = app.textFields["smb-domain"].firstMatch
        for _ in 0..<8 {
            if domain.exists && domain.isHittable { break }
            scrollForward(app)
        }
        XCTAssertTrue(domain.isHittable)
    }

    @MainActor
    private func openPage(_ name: String, id: String, in app: XCUIApplication) {
        // iOS 27.1+ presents Duo tabs in a vertical system toolbar.
        // Query the accessible button without assuming a bottom TabBar container.
        let pageIsVisible = {
            app.tables.matching(identifier: id).allElementsBoundByIndex.contains { page in
                let frame = page.frame
                return !frame.isEmpty && !frame.isNull && !frame.isInfinite &&
                    frame.intersects(app.frame) && page.isHittable
            }
        }
        // Rotation can temporarily make the tab unhittable. Wait for navigation
        // to become possible instead of silently skipping the tap. In a wide
        // split view the requested page can already be visible without a tab.
        var tab: XCUIElement?
        let navigationReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            if pageIsVisible() { return true }
            tab = self.visibleButton(name, in: app)
            return tab != nil
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [navigationReady], timeout: 30), .completed)
        tab?.tap()
        let pageReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            pageIsVisible()
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [pageReady], timeout: 30), .completed)
    }

    @MainActor
    private func scrollForward(_ app: XCUIApplication, page: String = "settings-page") {
        let table = app.tables[page].firstMatch
        // Drag in the inset-grouped table gutter. A UIButton can consume a
        // gesture that starts in the middle of the list on iOS 18 / iPhone SE.
        let start = table.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.78))
        let end = table.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.32))
        start.press(forDuration: 0.1, thenDragTo: end)
    }

    @MainActor
    private func visibleButton(_ id: String, in app: XCUIApplication) -> XCUIElement? {
        // During a split-view transition, the old compact controller may still
        // exist with an empty/off-screen frame. Do not ask XCTest to hit-test it.
        app.buttons.matching(identifier: id).allElementsBoundByIndex.first { element in
            let frame = element.frame
            return !frame.isEmpty && !frame.isNull && !frame.isInfinite &&
                frame.intersects(app.frame) && element.isHittable
        }
    }

    @MainActor
    func testLaunchAndRejectMissingCredentialBeforeStartingCamera() throws {
        let app = XCUIApplication()
        app.launch()
        let start = app.buttons["start-recording"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        XCTAssertTrue(start.isEnabled)
        start.tap()
        let error = app.staticTexts["error-message"].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(error.label.contains("令牌"))
        XCTAssertTrue(start.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Native launch and credential validation"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testManualFocusControlCanBeReachedOnSmallScreen() throws {
        let app = XCUIApplication()
        app.launch()
        openPage("设置", id: "settings-page", in: app)
        let focus = app.switches["focus-auto"].firstMatch
        for _ in 0..<12 {
            if focus.exists && focus.isHittable { break }
            scrollForward(app)
        }
        XCTAssertTrue(focus.isHittable)
        if focus.value as? String == "1" { focus.tap() }
        let switchedOff = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"), object: focus)
        // Hosted simulators can spend several seconds on one accessibility
        // snapshot after the table reloads. Allow another poll while still
        // requiring the switch to be off before using the manual lens slider.
        XCTAssertEqual(XCTWaiter.wait(for: [switchedOff], timeout: 30), .completed)
        let lens = app.sliders["lens-position"].firstMatch
        for _ in 0..<6 {
            if lens.waitForExistence(timeout: 1) && lens.isHittable { break }
            scrollForward(app)
        }
        XCTAssertTrue(lens.isHittable)
        lens.adjust(toNormalizedSliderPosition: 0.7)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Native manual focus controls (no physical camera)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testNativePickerAndSettingsSurviveRotationAndTabChanges() throws {
        let app = XCUIApplication()
        app.launch()
        openPage("设置", id: "settings-page", in: app)
        let fps = app.buttons["frame-rate"].firstMatch
        for _ in 0..<12 {
            if fps.exists && fps.isHittable { break }
            scrollForward(app)
        }
        XCTAssertTrue(fps.isHittable, app.debugDescription)
        fps.tap()
        let choice = app.buttons["24"].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 3))
        choice.tap()
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "24"), object: fps)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 5), .completed)
        openPage("录像", id: "recording-page", in: app)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let layout = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            // A foldable or multitasking window can stay portrait-shaped after
            // device rotation. Wait for a real page layout, not an aspect ratio.
            app.tables.matching(identifier: "recording-page").allElementsBoundByIndex.contains {
                !$0.frame.isEmpty && $0.frame.intersects(app.frame)
            }
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [layout], timeout: 10), .completed)
        for _ in 0..<8 {
            if visibleButton("start-recording", in: app) != nil { break }
            scrollForward(app, page: "recording-page")
        }
        XCTAssertNotNil(visibleButton("start-recording", in: app), app.debugDescription)
        XCUIDevice.shared.orientation = .portrait
        openPage("设置", id: "settings-page", in: app)
        for _ in 0..<12 {
            if fps.exists && fps.isHittable { break }
            scrollForward(app)
        }
        XCTAssertTrue(fps.label.contains("24"), "Resizing and navigation must retain unsaved settings")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Native layout after rotation"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
