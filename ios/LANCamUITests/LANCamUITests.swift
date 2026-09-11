import XCTest

final class LANCamUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testLaunchAndRejectMissingCredentialBeforeStartingCamera() throws {
        let app = XCUIApplication()
        app.launch()
        let start = app.buttons["start-recording"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        XCTAssertTrue(start.isEnabled)
        start.tap()
        let error = app.staticTexts["error-message"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.label.contains("令牌"))
        XCTAssertTrue(start.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Small-screen launch and credential validation"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testManualFocusControlCanBeReachedOnSmallScreen() throws {
        let app = XCUIApplication()
        app.launch()
        let focus = app.switches["focus-auto"]
        for _ in 0..<8 {
            if focus.exists && focus.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(focus.isHittable)
        if focus.value as? String == "1" { focus.tap() }
        let lens = app.sliders["lens-position"]
        for _ in 0..<3 {
            if lens.exists && lens.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(lens.isHittable)
        lens.adjust(toNormalizedSliderPosition: 0.7)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Manual focus settings layout (no physical camera)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
