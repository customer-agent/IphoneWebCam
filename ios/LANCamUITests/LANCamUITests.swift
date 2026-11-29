import XCTest

final class LANCamUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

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
    private func openPage(_ name: String, id: String, in app: XCUIApplication) {
        // iOS 27.1+ presents Duo tabs in a vertical system toolbar.
        // Query the accessible button without assuming a bottom TabBar container.
        let tab = app.buttons[name].firstMatch
        if tab.exists && tab.isHittable { tab.tap() }
        XCTAssertTrue(app.tables[id].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    private func scrollForward(_ app: XCUIApplication, page: String = "settings-page") {
        let table = app.tables[page].firstMatch
        let start = table.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.68))
        let end = table.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        start.press(forDuration: 0.1, thenDragTo: end)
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
        XCTAssertEqual(XCTWaiter.wait(for: [switchedOff], timeout: 5), .completed)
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
        XCTAssertTrue(fps.isHittable)
        fps.tap()
        let choice = app.buttons["24"].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 3))
        choice.tap()
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "24"), object: fps)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 5), .completed)
        openPage("录像", id: "recording-page", in: app)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let start = app.buttons["start-recording"].firstMatch
        for _ in 0..<8 {
            if start.exists && start.isHittable { break }
            scrollForward(app, page: "recording-page")
        }
        XCTAssertTrue(start.isHittable)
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
