//
//  A11yID.swift
//  OSSTempo
//
//  Stable accessibility identifiers (separate from VoiceOver labels) used as the
//  UI-test selectors. Never localized.
//

import Foundation

enum A11yID {
    static let findTrainerButton = "find-trainer-button"
    static let scanButton = "scan-button"
    static let reconnectButton = "reconnect-button"
    static let openSettingsButton = "open-settings-button"
    static let deviceRowPrefix = "device-row-"            // + peripheral UUID
    static func deviceRow(_ id: PeripheralID) -> String { deviceRowPrefix + id.raw.uuidString }

    static let statusPill = "status-pill"
    static let errorBanner = "error-banner"

    static let modePutt = "mode-putt"
    static let modeFull = "mode-full"

    static let transportStop = "transport-stop"
    static let transportSetPoint = "transport-setpoint"
    static let transportRun = "transport-run"
    static let transportOnce = "transport-once"

    static let reachHandle = "reach-handle"
    static let previewIndicator = "preview-indicator"     // visible only while previewing

    static let railsToggle = "rails-toggle"
    static let aimDotToggle = "aim-dot-toggle"
    static let aimWhenPicker = "aim-when-picker"
    static let overflowMenu = "overflow-menu"
    static let resetToDefaults = "reset-to-defaults"
    static let diagnostics = "diagnostics"

    // Saved configurations
    static let addConfig = "add-config"
    static let newPuttConfig = "new-putt-config"
    static let newFullConfig = "new-full-config"
    static let configRowPrefix = "config-row-"
    static func configRow(_ id: UUID) -> String { configRowPrefix + id.uuidString }
    static let configNameField = "config-name-field"
    static let editorDone = "editor-done"
    static let nowPracticingBar = "now-practicing-bar"
    static let nowPracticingPlay = "now-practicing-play"

    // Kept as "slider-readout-…" for UI-test stability even though the control is now
    // a numeric field (see ControlFlowUITests). Identifies the value TextField.
    static func sliderReadout(_ param: Param) -> String { "slider-readout-\(param)" }
    static func chainLink(_ param: Param) -> String { "chain-link-\(param)" }
}
