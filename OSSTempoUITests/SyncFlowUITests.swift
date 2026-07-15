//
//  SyncFlowUITests.swift
//  OSSTempoUITests
//
//  End-to-end multi-stick "sync" flows over the mock transport (-uitestMockBLE).
//  Covers the user-drivable paths (one-stick-unchanged, add→synced, stop-syncing,
//  add-fail retry). The event-driven paths (re-link, disband-write-lost, reconnect
//  reconcile, zombie-leader cleanup) are covered in-process by TempoControllerTests,
//  since XCUITest runs out-of-process and can't inject mid-session device events.
//  Selectors are stable A11yIDs, never localized labels.
//

import XCTest

final class SyncFlowUITests: XCTestCase {

    override func setUp() { continueAfterFailure = false }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uitestMockBLE"] + extra
        app.launch()
        return app
    }

    private let primaryRow = "device-row-F1DE0000-0000-4000-8000-000000000001"
    private let candidateRow = "candidate-row-F1DE0000-0000-4000-8000-000000000002"

    /// Connect to the primary stick, then re-open the connection sheet onto the roster.
    private func connectAndOpenRoster(_ app: XCUIApplication) {
        app.buttons["connect-chip"].tap()
        let find = app.buttons["find-trainer-button"]
        XCTAssertTrue(find.waitForExistence(timeout: 5))
        find.tap()
        let row = app.buttons[primaryRow]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        // The sheet auto-dismisses on connect; re-open it to land on the roster.
        XCTAssertTrue(app.buttons["now-practicing-bar"].waitForExistence(timeout: 5))
        app.buttons["connect-chip"].tap()
        XCTAssertTrue(app.buttons["add-stick-row"].waitForExistence(timeout: 5))
    }

    /// A one-stick user gets the "Add a stick" affordance but NO set roster / Stop syncing.
    func testOneStickShowsAddAffordanceButNoRoster() {
        let app = launch()
        connectAndOpenRoster(app)
        XCTAssertTrue(app.buttons["add-stick-row"].exists, "the add affordance is present with one stick")
        XCTAssertFalse(app.buttons["stop-syncing-button"].exists, "no Stop syncing until a set exists")
        XCTAssertFalse(app.staticTexts["set-badge"].exists, "no set badge with one stick")
    }

    /// Add a second stick → the set forms and the roster shows Stop syncing.
    func testAddStickReachesSyncedRoster() {
        let app = launch()
        connectAndOpenRoster(app)
        app.buttons["add-stick-row"].tap()

        let candidate = app.buttons[candidateRow]
        XCTAssertTrue(candidate.waitForExistence(timeout: 5), "the candidate stick appears in the add scan")
        candidate.tap()

        // Success is the leader's follower-count rising → the synced roster with Stop syncing.
        XCTAssertTrue(app.buttons["stop-syncing-button"].waitForExistence(timeout: 6),
                      "the set forms and the roster offers Stop syncing")
    }

    /// From a synced set, Stop syncing dissolves it back to the one-stick roster.
    func testStopSyncingReturnsToSolo() {
        let app = launch()
        connectAndOpenRoster(app)
        app.buttons["add-stick-row"].tap()
        let candidate = app.buttons[candidateRow]
        XCTAssertTrue(candidate.waitForExistence(timeout: 5))
        candidate.tap()

        let stop = app.buttons["stop-syncing-button"]
        XCTAssertTrue(stop.waitForExistence(timeout: 6))
        stop.tap()

        // Stop syncing is destructive → confirm before it dissolves the set (UX §5.5).
        // (.firstMatch: a confirmationDialog button resolves in two places in the a11y tree.)
        let confirm = app.buttons["stop-syncing-confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "a confirmation is required before dissolving the set")
        confirm.tap()

        // Back to solo: Stop syncing goes away, the plain add affordance remains.
        XCTAssertTrue(app.buttons["add-stick-row"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["stop-syncing-button"].exists, "the set dissolved")
    }

    /// A synced set renders one strip per stick in the editor's hero visualizer (a clear
    /// "multiple sticks paired" indicator), reflected in its accessibility value.
    func testSyncedSetShowsMultipleStripsInEditor() {
        let app = launch()
        connectAndOpenRoster(app)
        app.buttons["add-stick-row"].tap()
        let candidate = app.buttons[candidateRow]
        XCTAssertTrue(candidate.waitForExistence(timeout: 5))
        candidate.tap()
        XCTAssertTrue(app.buttons["stop-syncing-button"].waitForExistence(timeout: 6))

        // Leave the roster and open the tempo editor.
        app.buttons["connection-done"].tap()
        let bar = app.buttons["now-practicing-bar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.tap()

        // The hero strip now draws one row per stick; its a11y value names the set size.
        let viz = app.descendants(matching: .any).matching(identifier: "reach-handle").firstMatch
        XCTAssertTrue(viz.waitForExistence(timeout: 5))
        XCTAssertTrue(viz.label.contains("for 2 sticks"),
                      "the editor visualizer announces the paired set size; got: \(viz.label)")
    }

    /// A join that never confirms (addFail) lands on the retry screen — never a false "synced".
    func testAddFailShowsRetry() {
        let app = launch(["-uitestScenario", "addFail"])
        connectAndOpenRoster(app)
        app.buttons["add-stick-row"].tap()
        let candidate = app.buttons[candidateRow]
        XCTAssertTrue(candidate.waitForExistence(timeout: 5))
        candidate.tap()

        // The join deadline (T_JOIN+margin) elapses with no follower-count rise → Try again / Not now.
        // Never shows Stop syncing (that would be a false "synced").
        XCTAssertTrue(app.buttons["add-stick-cancel"].waitForExistence(timeout: 10),
                      "a failed join reaches the retry screen, not a false synced state")
        XCTAssertFalse(app.buttons["stop-syncing-button"].exists)
    }
}
