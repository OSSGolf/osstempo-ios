//
//  JourneyUITests.swift
//  OSSTempoUITests
//
//  The UI smoke suite: three journeys, one launch each, over the mock transport (-uitestMockBLE).
//  They prove the SwiftUI wiring that in-process tests cannot see: a tap reaches TempoController
//  and its state comes back as the right text. Every BEHAVIOUR (which values a preset writes, sync
//  formation and failure, firmware fallbacks, drill sequencing and timing) is asserted in the unit
//  tests over FakeTransport + ManualScheduler, which run in about a second. See TESTING.md before
//  adding a UI test: add one only for wiring a unit test cannot reach, and prefer extending a
//  journey to adding a launch.
//
//  Selectors are stable accessibility identifiers (A11yID), never localized labels; waits are
//  condition-based (waitForExistence / predicate), never fixed sleeps.
//

import XCTest

// XCUIApplication and XCUIElement are main-actor types, and so is everything here that drives them.
@MainActor
final class JourneyUITests: XCTestCase {

    /// One ceiling for every wait. Waits return as soon as the condition holds, so a generous
    /// ceiling costs nothing on a pass and only bounds how long a real failure takes to report.
    private let wait: TimeInterval = 10

    private let primaryRow = "device-row-F1DE0000-0000-4000-8000-000000000001"
    private let candidateRow = "candidate-row-F1DE0000-0000-4000-8000-000000000002"

    override func setUp() { continueAfterFailure = false }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uitestMockBLE"] + extra
        app.launch()
        return app
    }

    /// Chip → sheet → scan → device row; lands on the home once the library seeds from the stick.
    private func connect(_ app: XCUIApplication) {
        let chip = app.buttons["connect-chip"]
        XCTAssertTrue(chip.waitForExistence(timeout: wait), "the connection chip is on the home, unconnected")
        chip.tap()
        let find = app.buttons["find-trainer-button"]
        XCTAssertTrue(find.waitForExistence(timeout: wait))
        find.tap()
        let row = app.buttons[primaryRow]
        XCTAssertTrue(row.waitForExistence(timeout: wait), "the mock stick is discovered")
        row.tap()
        XCTAssertTrue(app.buttons["now-practicing-bar"].waitForExistence(timeout: wait),
                      "connecting seeds the library and shows the active configuration")
    }

    private func waitFor(_ element: XCUIElement, _ key: String, containing text: String) -> Bool {
        let predicate = NSPredicate(format: "\(key) CONTAINS %@", text)
        return XCTWaiter.wait(for: [expectation(for: predicate, evaluatedWith: element)], timeout: wait) == .completed
    }

    // MARK: Practice: connect, reverse the strip, pick a pro tempo

    func testPracticeJourney() {
        let app = launch()
        connect(app)
        app.buttons["now-practicing-bar"].tap()
        XCTAssertTrue(app.buttons["transport-run"].waitForExistence(timeout: wait), "the editor opens")

        // A device-local toggle round-trips through the stick.
        let flip = app.switches["flip-toggle"]
        XCTAssertTrue(flip.waitForExistence(timeout: wait))
        XCTAssertEqual(flip.value as? String, "0")
        flip.tap()
        XCTAssertTrue(waitFor(flip, "value", containing: "1"), "the toggle reflects the reversed stick")

        // A green speed reaches the controller, and the suggested length follows it. The readout's
        // value is the backswing alone ("Backswing n cm"): its status line changes with the green
        // whether or not the length moves, so only the value can show that the length did.
        let fast = app.buttons["green-speed-fast"]
        XCTAssertTrue(fast.waitForExistence(timeout: wait))
        for _ in 0..<6 where !fast.isHittable { app.swipeUp() }
        let readout = app.descendants(matching: .any)["putt-length-readout"].firstMatch
        XCTAssertTrue(readout.waitForExistence(timeout: wait))
        let before = readout.value as? String ?? ""
        XCTAssertTrue(before.hasPrefix("Backswing "), "the readout's value is the backswing")
        fast.tap()
        let speed = app.descendants(matching: .any)["green-speed"].firstMatch
        XCTAssertTrue(waitFor(speed, "value", containing: "fast"), "the green speed control reads Fast")
        XCTAssertEqual(speed.value as? String, "Stimp 12, fast")
        let moved = NSPredicate(format: "value != %@", before)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: moved, evaluatedWith: readout)], timeout: wait), .completed,
                       "the suggested backswing follows the green")

        // A menu pick writes its numbers, and the picker label is derived back from them.
        let picker = app.buttons["pro-tempo-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: wait))
        for _ in 0..<6 where !picker.isHittable { app.swipeUp() }
        picker.tap()
        let woods = app.buttons["Tiger Woods 1 · 660 / 300 ms"]
        XCTAssertTrue(woods.waitForExistence(timeout: wait))
        woods.tap()
        XCTAssertTrue(waitFor(app.textFields["slider-readout-backswingMs"], "value", containing: "660 ms"))
        XCTAssertEqual(app.textFields["slider-readout-downswingMs"].value as? String, "300 ms")
        XCTAssertTrue((picker.value as? String ?? "").contains("Tiger Woods 1"))
    }

    // MARK: Sync: add a second stick, then stop syncing (with its confirmation)

    func testSyncJourney() {
        let app = launch()
        connect(app)
        app.buttons["connect-chip"].tap()
        let add = app.buttons["add-stick-row"]
        XCTAssertTrue(add.waitForExistence(timeout: wait), "the roster offers to add a stick")
        XCTAssertFalse(app.buttons["stop-syncing-button"].exists, "no set with one stick")
        add.tap()

        let candidate = app.buttons[candidateRow]
        XCTAssertTrue(candidate.waitForExistence(timeout: wait), "the second stick appears in the add scan")
        candidate.tap()
        let stop = app.buttons["stop-syncing-button"]
        XCTAssertTrue(stop.waitForExistence(timeout: wait), "the set forms")
        stop.tap()

        // .firstMatch: a confirmationDialog button resolves in two places in the a11y tree.
        let confirm = app.buttons["stop-syncing-confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: wait), "dissolving the set asks first")
        confirm.tap()
        XCTAssertTrue(app.buttons["add-stick-row"].waitForExistence(timeout: wait))
        XCTAssertFalse(app.buttons["stop-syncing-button"].exists, "back to one stick")
    }

    // MARK: Training (no stick): edit per-distance tempos, run the drill, end it

    func testTrainingJourney() {
        let app = launch(["-uitestPrimed"])
        let tab = app.tabBars.buttons["Training"]
        XCTAssertTrue(tab.waitForExistence(timeout: wait))
        tab.tap()
        XCTAssertTrue(app.buttons["drill-start"].waitForExistence(timeout: wait))
        XCTAssertTrue(app.buttons["drill-picker"].label.contains("Ladder"))

        app.buttons["drill-edit"].tap()
        let row = app.buttons["drill-row-tempo-2"]                 // the ladder's 10 ft
        XCTAssertTrue(row.waitForExistence(timeout: wait))
        XCTAssertTrue((row.value as? String ?? "").contains("Auto · Scheffler long · 640 / 320 ms"))
        row.tap()
        let woods = app.buttons["Tiger Woods 1 · 660 / 300 ms"]
        XCTAssertTrue(woods.waitForExistence(timeout: wait), "the row's menu lists the putt presets")
        woods.tap()
        XCTAssertTrue(waitFor(row, "value", containing: "Tiger Woods 1 · 660 / 300 ms"))

        app.swipeUp()                                              // out from under the floating tab bar
        app.buttons["drill-set-all-tempo"].tap()
        let mine = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "My tempo · ")).firstMatch
        XCTAssertTrue(mine.waitForExistence(timeout: wait))
        mine.tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()       // back to Training
        XCTAssertTrue(waitFor(app.buttons["drill-picker"], "label", containing: "edited"))

        app.buttons["drill-start"].tap()
        let status = app.staticTexts["drill-run-status"]
        XCTAssertTrue(status.waitForExistence(timeout: wait))
        XCTAssertTrue(waitFor(status, "label", containing: "Move to 3 ft"))
        XCTAssertTrue(app.staticTexts["drill-run-putt"].label.contains("Putt 1 of 10"))
        XCTAssertTrue(app.staticTexts["drill-run-tempo"].label.contains("My tempo · "))
        app.buttons["drill-end"].tap()
        XCTAssertTrue(app.buttons["drill-start"].waitForExistence(timeout: wait), "back to the setup")
    }
}
