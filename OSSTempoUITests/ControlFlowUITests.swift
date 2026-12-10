//
//  ControlFlowUITests.swift
//  OSSTempoUITests
//
//  Configurations list + editor interactions over the mock transport.
//

import XCTest

final class ControlFlowUITests: XCTestCase {

    override func setUp() { continueAfterFailure = false }

    private let deviceRowID = "device-row-F1DE0000-0000-4000-8000-000000000001"

    /// Launches on the (ungated) library, opens the connection sheet from the status
    /// chip, scans and connects, then lands back on the list once it seeds from the
    /// device (the now-practicing bar appears with an active config).
    private func connectedApp(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uitestMockBLE"] + extra
        app.launch()
        let chip = app.buttons["connect-chip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        chip.tap()
        app.buttons["find-trainer-button"].tap()
        let row = app.buttons[deviceRowID]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.buttons["now-practicing-bar"].waitForExistence(timeout: 5),
                      "lands on the configurations list with an active config")
        return app
    }

    /// Opens the active config's editor via the now-practicing bar.
    private func openActiveEditor(_ app: XCUIApplication) {
        app.buttons["now-practicing-bar"].tap()
        XCTAssertTrue(app.buttons["transport-run"].waitForExistence(timeout: 5), "editor opened")
    }

    func testFullConfigShowsTopHoldPuttDoesNot() {
        let app = connectedApp()
        // Seeded active config is Putt: its editor has no top-hold control.
        openActiveEditor(app)
        XCTAssertFalse(app.textFields["slider-readout-topHoldMs"].exists)
        app.buttons["editor-done"].tap()
        // Create a full-swing config; it activates and opens the editor with top-hold.
        app.buttons["add-config"].tap()
        app.buttons["new-full-config"].tap()
        XCTAssertTrue(app.textFields["slider-readout-topHoldMs"].waitForExistence(timeout: 5),
                      "top-hold appears in a full-swing config")
    }

    func testRailsToggleInEditor() {
        let app = connectedApp()
        openActiveEditor(app)
        XCTAssertTrue(app.switches["rails-toggle"].waitForExistence(timeout: 3))
    }

    func testFlipToggleOnTheStripCard() {
        // Orientation sits on the hero strip card, not in "Look": it is the one control here that
        // is not part of the saved setup, and it belongs on the picture it transforms.
        let app = connectedApp()
        openActiveEditor(app)
        let toggle = app.switches["flip-toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 3))
        XCTAssertTrue(toggle.isEnabled, "a connected stick with current firmware can be reversed")
        XCTAssertEqual(toggle.value as? String, "0", "starts unreversed")
        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "1", "the toggle reflects the reversed stick")
    }

    /// Firmware predating 0014 must still connect and drive everything else — only this one
    /// control is unavailable, and it says why rather than silently doing nothing.
    func testFlipToggleDisabledOnOlderFirmware() {
        let app = connectedApp(["-uitestScenario", "missingFlip"])
        openActiveEditor(app)
        let toggle = app.switches["flip-toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 3))
        XCTAssertFalse(toggle.isEnabled, "a stick without 0014 cannot be reversed")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'firmware'"))
                         .firstMatch.waitForExistence(timeout: 3),
                      "the disabled toggle explains itself")
    }

    /// Picking a pro's putting tempo applies it at once (no confirm), and the picker's selection is
    /// derived from the numbers it wrote.
    func testPickingAProTempoAppliesItExactly() {
        let app = connectedApp()
        openActiveEditor(app)                                     // the seeded Putt config
        let picker = app.buttons["pro-tempo-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 3), "putt mode shows the pro tempo picker")
        for _ in 0..<6 where !picker.isHittable { app.swipeUp() }
        XCTAssertTrue((picker.value as? String ?? "").hasPrefix("Custom · 650 / 325 ms"),
                      "the stick's default is no pro's tempo")
        picker.tap()
        let woods = app.buttons["Tiger Woods 1 · 660 / 300 ms"]
        XCTAssertTrue(woods.waitForExistence(timeout: 3), "each option's label carries its numbers")
        woods.tap()
        XCTAssertEqual(app.textFields["slider-readout-backswingMs"].value as? String, "660 ms")
        XCTAssertEqual(app.textFields["slider-readout-downswingMs"].value as? String, "300 ms")
        XCTAssertEqual(picker.label, "Pro tempo")
        XCTAssertTrue((picker.value as? String ?? "").contains("Tiger Woods 1"),
                      "the picker reads the pro whose numbers the putt now holds")
    }

    /// Full swing has its own list, in sections. A new full-swing configuration starts on Tour
    /// Tempo 24/8 (the default), and picking Corey Conners writes his numbers with no top pause.
    func testPickingAFullSwingProTempoAppliesItExactly() {
        let app = connectedApp()
        app.buttons["add-config"].tap()
        app.buttons["new-full-config"].tap()                     // activates it and opens the editor
        let picker = app.buttons["pro-tempo-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "full swing shows the pro tempo picker too")
        for _ in 0..<6 where !picker.isHittable { app.swipeUp() }
        XCTAssertTrue((picker.value as? String ?? "").contains("Tiger Woods 1, Ernie Els, Fred Couples"),
                      "the full-swing default is Tour Tempo 24/8")
        XCTAssertTrue(app.otherElements["full-ratio-readout"].exists || app.staticTexts["full-ratio-readout"].exists,
                      "the ratio readout sits under the full-swing downswing")
        picker.tap()
        let conners = app.buttons["Corey Conners · 937 / 262 ms"]
        XCTAssertTrue(conners.waitForExistence(timeout: 3), "the measured section lists Conners")
        XCTAssertFalse(app.buttons["Tiger Woods 1 · 660 / 300 ms"].exists, "no putt entries in full swing")
        conners.tap()
        XCTAssertEqual(app.textFields["slider-readout-backswingMs"].value as? String, "937 ms")
        XCTAssertEqual(app.textFields["slider-readout-downswingMs"].value as? String, "262 ms")
        XCTAssertEqual(app.textFields["slider-readout-topHoldMs"].value as? String, "0 ms")
        XCTAssertTrue((picker.value as? String ?? "").contains("Corey Conners"),
                      "the picker reads the entry whose numbers the swing now holds")
    }

    func testTransportSetPointShowsPreview() {
        let app = connectedApp()
        openActiveEditor(app)
        app.buttons["transport-once"].tap()
        let setPoint = app.buttons["transport-setpoint"]
        XCTAssertTrue(setPoint.exists)
        setPoint.tap()
        // Set point engages preview → the aiming indicator appears.
        XCTAssertTrue(app.staticTexts["preview-indicator"].waitForExistence(timeout: 3))
    }

    func testAddFullConfigThenReturnToList() {
        let app = connectedApp()
        app.buttons["add-config"].tap()
        app.buttons["new-full-config"].tap()
        XCTAssertTrue(app.buttons["editor-done"].waitForExistence(timeout: 5))
        app.buttons["editor-done"].tap()
        // Back on the list; the bar still shows an active config.
        XCTAssertTrue(app.buttons["now-practicing-bar"].waitForExistence(timeout: 3))
    }
}
