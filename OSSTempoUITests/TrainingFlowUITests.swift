//
//  TrainingFlowUITests.swift
//  OSSTempoUITests
//
//  The Training tab, run on screen (no trainer connected, so the app times each stroke itself):
//  the ladder starts, plays its first putt and carries on to the next with no tap; the editor
//  changes the drill. The connected path, where the stick's own "stroke done" moves the drill on,
//  is covered by DrillRunnerTests over the fake transport.
//

import XCTest

final class TrainingFlowUITests: XCTestCase {

    override func setUp() { continueAfterFailure = false }

    private func trainingTab() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uitestMockBLE", "-uitestPrimed"]
        app.launch()
        let tab = app.tabBars.buttons["Training"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "a Training tab beside Practice")
        tab.tap()
        XCTAssertTrue(app.buttons["drill-start"].waitForExistence(timeout: 5))
        return app
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        return XCTWaiter.wait(for: [expectation(for: predicate, evaluatedWith: element)], timeout: timeout) == .completed
    }

    func testLadderRunsAndCarriesOnByItself() {
        let app = trainingTab()
        XCTAssertTrue(app.buttons["drill-picker"].label.contains("Ladder"))
        XCTAssertTrue(app.staticTexts["drill-summary"].label.contains("40 putts"))

        app.buttons["drill-start"].tap()
        let status = app.staticTexts["drill-run-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(status, containing: "Move to 3 ft", timeout: 3))
        XCTAssertTrue(app.staticTexts["drill-run-putt"].label.contains("Putt 1 of 10"))
        // The putt's tempo under the distance: the ladder's 3 ft is Auto, so Scheffler's short putts.
        XCTAssertTrue(app.staticTexts["drill-run-tempo"].label.contains("Scottie Scheffler, short putts · 475 / 300 ms"))

        // The first putt plays, then the drill moves to the second with nothing tapped.
        XCTAssertTrue(waitForLabel(status, containing: "follow the light", timeout: 15))
        XCTAssertTrue(waitForLabel(app.staticTexts["drill-run-putt"], containing: "Putt 2 of 10", timeout: 15))

        app.buttons["drill-pause"].tap()
        XCTAssertTrue(waitForLabel(status, containing: "Paused", timeout: 3))
        app.buttons["drill-end"].tap()
        XCTAssertTrue(app.buttons["drill-start"].waitForExistence(timeout: 3), "back to the setup")
    }

    func testEditorChangesTheDrill() {
        let app = trainingTab()
        app.buttons["drill-edit"].tap()
        let add = app.buttons["drill-add-set"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()                                               // a fifth distance: 20 ft ×10
        app.navigationBars.buttons.element(boundBy: 0).tap()    // back to Training
        let summary = app.staticTexts["drill-summary"]
        XCTAssertTrue(waitForLabel(summary, containing: "50 putts", timeout: 3))
        XCTAssertTrue(summary.label.contains("20 ft ×10"))
        XCTAssertTrue(app.buttons["drill-picker"].label.contains("edited"))
    }

    func testEditorSetsOneDistancesTempoThenEvery() {
        let app = trainingTab()
        app.buttons["drill-edit"].tap()
        let row = app.buttons["drill-row-tempo-2"]              // the ladder's 10 ft
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(row.label, "Tempo for 10 ft")
        XCTAssertTrue((row.value as? String ?? "").contains("Auto · Scheffler long · 640 / 320 ms"))
        XCTAssertTrue((app.buttons["drill-row-tempo-0"].value as? String ?? "").contains("Auto · Scheffler short"))

        row.tap()
        let woods = app.buttons["Tiger Woods 1 · 660 / 300 ms"]
        XCTAssertTrue(woods.waitForExistence(timeout: 3), "the putt presets are in the row's menu")
        XCTAssertFalse(app.buttons["Hideki Matsuyama · 1015 / 240 ms · 200 ms pause"].exists, "no full-swing entries")
        woods.tap()
        XCTAssertTrue(waitForValue(row, containing: "Tiger Woods 1 · 660 / 300 ms", timeout: 3))
        XCTAssertTrue((app.buttons["drill-row-tempo-3"].value as? String ?? "").contains("Auto"), "only that row changed")

        app.swipeUp()                                           // out from under the floating tab bar
        app.buttons["drill-set-all-tempo"].tap()
        let mine = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "My tempo · ")).firstMatch
        XCTAssertTrue(mine.waitForExistence(timeout: 3))
        mine.tap()
        app.swipeDown()                                         // the Form only exposes rows on screen
        for i in 0..<4 {
            XCTAssertTrue(waitForValue(app.buttons["drill-row-tempo-\(i)"], containing: "My tempo · ", timeout: 3))
        }

        app.navigationBars.buttons.element(boundBy: 0).tap()    // back to Training
        XCTAssertTrue(waitForLabel(app.buttons["drill-picker"], containing: "edited", timeout: 3))
        app.buttons["drill-start"].tap()
        let tempo = app.staticTexts["drill-run-tempo"]
        XCTAssertTrue(tempo.waitForExistence(timeout: 5))
        XCTAssertTrue(tempo.label.contains("My tempo · "))
        app.buttons["drill-end"].tap()
        XCTAssertTrue(app.buttons["drill-start"].waitForExistence(timeout: 3))
    }

    private func waitForValue(_ element: XCUIElement, containing text: String, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "value CONTAINS %@", text)
        return XCTWaiter.wait(for: [expectation(for: predicate, evaluatedWith: element)], timeout: timeout) == .completed
    }
}
