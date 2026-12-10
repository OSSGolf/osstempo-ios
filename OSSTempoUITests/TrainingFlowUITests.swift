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
}
