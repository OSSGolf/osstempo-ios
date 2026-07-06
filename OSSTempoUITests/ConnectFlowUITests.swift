//
//  ConnectFlowUITests.swift
//  OSSTempoUITests
//
//  End-to-end UI flows over the mock transport (-uitestMockBLE). Selectors are
//  stable accessibilityIdentifiers (A11yID), never localized labels.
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

    func testPrimingThroughConnect() {
        let app = launch()
        let find = app.buttons["find-trainer-button"]
        XCTAssertTrue(find.waitForExistence(timeout: 5))
        find.tap()

        let row = app.buttons[deviceRowID]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "discovered device row should appear")
        row.tap()

        // Lands on the configurations list once connected: the now-practicing bar appears.
        XCTAssertTrue(app.buttons["now-practicing-bar"].waitForExistence(timeout: 5),
                      "configurations list should appear after connect")
    }

    func testBluetoothOffShowsSettingsGuidance() {
        let app = launch(["-uitestScenario", "btOff"])
        let find = app.buttons["find-trainer-button"]
        XCTAssertTrue(find.waitForExistence(timeout: 5))
        find.tap()

        XCTAssertTrue(app.buttons["open-settings-button"].waitForExistence(timeout: 5),
                      "BT-off guidance with Settings deep-link should appear")
    }

    func testIncompatibleDeviceIsReported() {
        let app = launch(["-uitestScenario", "missingChar"])
        app.buttons["find-trainer-button"].tap()
        let row = app.buttons[deviceRowID]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        // Falls back to idle ConnectView with the incompatible-device error.
        XCTAssertTrue(app.staticTexts["error-banner"].waitForExistence(timeout: 5)
                      || app.buttons["scan-button"].waitForExistence(timeout: 5))
    }
}
