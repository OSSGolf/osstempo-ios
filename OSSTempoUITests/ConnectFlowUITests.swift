//
//  ConnectFlowUITests.swift
//  OSSTempoUITests
//
//  End-to-end UI flows over the mock transport (-uitestMockBLE). The app is NOT gated
//  on a connection: it opens straight onto the configuration library, and connecting
//  happens through the non-blocking status chip → ConnectionSheet. Selectors are stable
//  accessibilityIdentifiers (A11yID), never localized labels.
//

import XCTest

final class ConnectFlowUITests: XCTestCase {

    override func setUp() { continueAfterFailure = false }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uitestMockBLE"] + extra
        app.launch()
        return app
    }

    // device-row-<FakeTransport.deviceID uuid>
    private let deviceRowID = "device-row-F1DE0000-0000-4000-8000-000000000001"

    /// The app opens onto the library with a visible, tappable connection chip — no gate.
    private func openConnectionSheet(_ app: XCUIApplication) {
        let chip = app.buttons["connect-chip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "connection chip is visible on the home, unconnected")
        chip.tap()
    }

    func testConnectThroughSheet() {
        let app = launch()
        openConnectionSheet(app)

        let find = app.buttons["find-trainer-button"]
        XCTAssertTrue(find.waitForExistence(timeout: 5))
        find.tap()

        let row = app.buttons[deviceRowID]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "discovered device row should appear")
        row.tap()

        // On connect the sheet dismisses and the library seeds from the device: the
        // now-practicing bar appears on the home.
        XCTAssertTrue(app.buttons["now-practicing-bar"].waitForExistence(timeout: 5),
                      "seeded configuration list should appear after connect")
    }

    /// The core of the de-gating: the app is fully usable with no trainer at all.
    func testUsableWithoutConnection() {
        let app = launch()
        // Chip reads "Connect" and the library is reachable immediately — no connect wall.
        XCTAssertTrue(app.buttons["connect-chip"].waitForExistence(timeout: 5))

        // Add and edit a configuration entirely offline (empty-state CTA).
        app.buttons["add-config-empty"].tap()
        app.buttons["new-putt-config"].tap()
        XCTAssertTrue(app.buttons["editor-done"].waitForExistence(timeout: 5),
                      "the editor opens without any Bluetooth connection")
        // The transport controls are present and interactive offline (drive the on-screen strip).
        XCTAssertTrue(app.buttons["transport-run"].exists)
        app.buttons["transport-run"].tap()
        app.buttons["editor-done"].tap()
        XCTAssertTrue(app.buttons["now-practicing-bar"].waitForExistence(timeout: 3),
                      "the added config is usable on the home, still unconnected")
    }

    func testBluetoothOffShowsSettingsGuidance() {
        let app = launch(["-uitestScenario", "btOff"])
        openConnectionSheet(app)
        let find = app.buttons["find-trainer-button"]
        XCTAssertTrue(find.waitForExistence(timeout: 5))
        find.tap()

        XCTAssertTrue(app.buttons["open-settings-button"].waitForExistence(timeout: 5),
                      "BT-off guidance with Settings deep-link should appear in the sheet")
    }

    func testIncompatibleDeviceIsReported() {
        let app = launch(["-uitestScenario", "missingChar"])
        openConnectionSheet(app)
        app.buttons["find-trainer-button"].tap()
        let row = app.buttons[deviceRowID]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        // Falls back to the idle sheet with the incompatible-device error.
        XCTAssertTrue(app.staticTexts["error-banner"].waitForExistence(timeout: 5)
                      || app.buttons["scan-button"].waitForExistence(timeout: 5))
    }
}
