import XCTest

/// Taps through the app with invented demo data while tools/record_demo.sh records the screen.
final class DemoTour: XCTestCase {
    private let app = XCUIApplication()

    private func pause(_ seconds: Double = 1.5) { Thread.sleep(forTimeInterval: seconds) }

    /// A slow drag, so the recording shows the content moving.
    private func scroll(_ distance: CGFloat) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: distance > 0 ? 0.75 : 0.35))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -distance)),
                   withVelocity: 500, thenHoldForDuration: 0.1)
        pause(1)
    }

    private func back() {
        app.navigationBars.buttons.element(boundBy: 0).tap()
        pause(1)
    }

    private func tapText(_ text: String) {
        let item = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "missing: \(text)")
        item.tap()
        pause()
    }

    func testTour() {
        continueAfterFailure = false
        // Goal figures chosen so the demo year shows real progress.
        app.launchArguments = ["-loadDemo", "YES", "-goalYear", "2026", "-goalTarget", "50000",
                               "-goalDayRate", "450", "-goalBudget", "3100"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Income and spending"].waitForExistence(timeout: 20))
        pause(5)
        print("TOUR_START \(Date().timeIntervalSince1970)")
        pause(2)

        // Overview, then the transactions behind one figure.
        scroll(420)
        tapText("Living abroad")
        back()
        scroll(-420)
        scroll(-200)

        // The savings goal.
        tapText("goal: save")
        scroll(420)
        scroll(420)
        back()

        // Spending, leaving one category out of the average.
        app.tabBars.buttons["Spending"].tap()
        pause(2)
        scroll(300)
        app.buttons["Leave out Mortgage & housing"].firstMatch.tap()
        pause()
        XCTAssertTrue(app.buttons["Count everything"].exists)
        scroll(-400)
        pause()

        // Before and after the move.
        app.tabBars.buttons["UK vs now"].tap()
        pause(2)
        app.buttons["Choose what counts"].tap()
        pause(2)
        let family = app.switches.containing(NSPredicate(format: "label CONTAINS 'Family'")).firstMatch
        XCTAssertEqual(family.value as? String, "0") // one-off costs start switched off
        family.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        pause()
        XCTAssertEqual(family.value as? String, "1")
        family.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        pause()
        app.buttons["Done"].tap()
        pause()
        scroll(420)

        // Confirm a guessed Grab charge.
        app.tabBars.buttons["Transactions"].tap()
        pause()
        let guess = app.cells.containing(NSPredicate(format: "label CONTAINS %@", "(guess)")).firstMatch
        XCTAssertTrue(guess.waitForExistence(timeout: 5))
        guess.swipeLeft()
        pause()
        app.buttons["Food"].firstMatch.tap()
        pause(2)
        print("TOUR_END \(Date().timeIntervalSince1970)")
    }
}
