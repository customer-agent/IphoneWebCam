import XCTest

final class LANCamUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    private func scrollForward(_ app: XCUIApplication) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        start.press(forDuration: 0.1, thenDragTo: end)
    }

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
        for _ in 0..<12 {
            if focus.exists && focus.isHittable { break }
            scrollForward(app)
        }
        XCTAssertTrue(focus.isHittable)
        if focus.value as? String == "1" {
            // SwiftUI can expose the whole labelled row as the switch's frame.
            // Tap its trailing control, then verify the state before scrolling.
            focus.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        let switchedOff = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"), object: focus)
        let changed = XCTWaiter.wait(for: [switchedOff], timeout: 5) == .completed
        if !changed { print("Focus did not switch off:\n" + app.debugDescription) }
        XCTAssertTrue(changed, "Manual focus must be selected before looking for the lens slider")
        let lens = app.sliders["lens-position"]
        for _ in 0..<6 {
            if lens.waitForExistence(timeout: 1) && lens.isHittable { break }
            scrollForward(app)
        }
        if !lens.exists || !lens.isHittable { print("Lens slider unavailable:\n" + app.debugDescription) }
        XCTAssertTrue(lens.isHittable)
        lens.adjust(toNormalizedSliderPosition: 0.7)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Manual focus settings layout (no physical camera)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
