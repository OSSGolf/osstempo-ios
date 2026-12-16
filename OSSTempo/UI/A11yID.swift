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
    static let connectChip = "connect-chip"               // tappable status chip → connection sheet
    static let connectionSheet = "connection-sheet"
    static let connectionDone = "connection-done"         // dismiss the connection sheet
    static let disconnectButton = "disconnect-button"
    static let forgetButton = "forget-button"
    static let errorBanner = "error-banner"

    static let modePutt = "mode-putt"
    static let modeFull = "mode-full"

    static let transportStop = "transport-stop"
    static let transportSetPoint = "transport-setpoint"
    static let transportRun = "transport-run"
    static let transportOnce = "transport-once"

    static let reachHandle = "reach-handle"
    static let previewIndicator = "preview-indicator"     // visible only while previewing
    static let offIndicator = "off-indicator"             // visible only while the stick is off

    // Power and auto-off timer
    static let powerToggle = "power-toggle"               // "Turn off" / "Turn on"
    static let powerStatus = "power-status"               // "On" / "Off" / "Off in 12:34"
    static func autoOffPick(_ minutes: Int) -> String { "auto-off-\(minutes)" }
    static let autoOffCustom = "auto-off-custom"
    static let autoOffCancel = "auto-off-cancel"
    static let autoOffNote = "auto-off-note"              // why the timer is unavailable, when it is

    static let railsToggle = "rails-toggle"
    static let flipToggle = "flip-toggle"
    static let followThroughToggle = "follow-through-toggle"
    static let tailRow = "tail-row"
    static let throughPicker = "through-swing-picker"
    static let rollingStartToggle = "rolling-start-toggle"
    static let proTempoPicker = "pro-tempo-picker"
    static func ratioReadout(_ mode: Mode) -> String { mode == .putt ? "putt-ratio-readout" : "full-ratio-readout" }
    static func puttLength(_ feet: Double) -> String { "putt-length-\(PuttDistance.label(feet: feet).replacingOccurrences(of: " ", with: ""))" }
    static let puttLengthAdd = "putt-length-add"
    static let puttLengthReadout = "putt-length-readout"
    static let puttLengthSave = "putt-length-save"
    static let puttLengthReset = "putt-length-reset"

    // The Green card (GreenCard) and the calibration
    static func greenSpeed(_ name: String) -> String { "green-speed-\(name.lowercased())" }   // Slow / Medium / Fast
    static let greenSpeedStepper = "green-speed"          // adjustable: "Stimp 10, medium"
    static let greenSlope = "green-slope"                 // adjustable: "Level", "Downhill 2%"
    static let greenPast = "green-past"                   // adjustable: "12 in"
    static let greenDrillNote = "green-drill-note"        // "Finish the drill first", while a drill runs
    static let greenCalibration = "green-calibration"     // "Your stroke: +8% backswing"
    static let greenCalibrate = "green-calibrate"
    static let greenCalibrationReset = "green-calibration-reset"
    static let greenCalibrationNote = "green-calibration-note"   // why Calibrate is unavailable

    // The Carry card (Wedge).
    static let carryStepper = "carry-stepper"             // adjustable: "51 yards"
    static let carryField = "carry-field"                 // a typed carry, yards
    static let carrySet = "carry-set"
    static let carryLoft = "carry-loft"                   // adjustable: "56 degrees"
    static func carryTrajectory(_ name: String) -> String { "carry-trajectory-\(name)" }   // low / standard / high
    static let carryResult = "carry-result"               // the suggestion, or what the swing carries
    static let carryAgain = "carry-suggest-again"
    static let carryCalibration = "carry-calibration"     // "Not calibrated"
    static let carryCalibrate = "carry-calibrate"
    static let carryCalibrationReset = "carry-calibration-reset"
    static let carryCalibrationNote = "carry-calibration-note"   // why Calibrate is unavailable
    static let carryCalibrationField = "carry-calibration-field"
    static let carryCalibrationApply = "carry-calibration-apply"
    static let calibrationRoll = "calibration-roll"
    static let calibrationMessage = "calibration-message"
    static let calibrationApply = "calibration-apply"
    static let calibrationCancel = "calibration-cancel"
    static let aimDotToggle = "aim-dot-toggle"
    static let aimWhenPicker = "aim-when-picker"
    static let overflowMenu = "overflow-menu"
    static let resetToDefaults = "reset-to-defaults"
    static let diagnostics = "diagnostics"

    // Saved configurations
    static let addConfig = "add-config"
    static let addConfigEmpty = "add-config-empty"        // the empty-state CTA (distinct from the toolbar +)
    static let newPuttConfig = "new-putt-config"
    static let newFullConfig = "new-full-config"
    static let newWedgeConfig = "new-wedge-config"
    static func newConfig(_ mode: Mode) -> String {
        switch mode {
        case .putt:  return newPuttConfig
        case .full:  return newFullConfig
        case .wedge: return newWedgeConfig
        }
    }
    static let configRowPrefix = "config-row-"
    static func configRow(_ id: UUID) -> String { configRowPrefix + id.uuidString }
    static let configNameField = "config-name-field"
    static let editorDone = "editor-done"
    static let nowPracticingBar = "now-practicing-bar"
    static let nowPracticingPlay = "now-practicing-play"

    // Sync (multi-stick)
    static let addStickRow = "add-stick-row"              // "Add a stick" affordance in the roster
    static let addStickCancel = "add-stick-cancel"
    static let stopSyncingButton = "stop-syncing-button"
    static let stopSyncingConfirm = "stop-syncing-confirm"   // confirmation-dialog destructive action
    static let setNoticeToast = "set-notice-toast"           // transient "Sync ended" / disband-failed banner
    static let setBadge = "set-badge"                     // the ⚭N badge on the now-practicing bar
    static let candidateRowPrefix = "candidate-row-"      // + peripheral UUID (add-scan list)
    static func candidateRow(_ id: PeripheralID) -> String { candidateRowPrefix + id.raw.uuidString }
    static let memberRowPrefix = "member-row-"            // + peripheral UUID (roster)
    static func memberRow(_ id: PeripheralID) -> String { memberRowPrefix + id.raw.uuidString }
    static func blinkButton(_ id: PeripheralID) -> String { "blink-" + id.raw.uuidString }
    static let blinkThisStick = "blink-this-stick"        // Blink on the connected clock stick row

    // Training tab (TrainingView)
    static let drillPicker = "drill-picker"
    static let drillSummary = "drill-summary"
    static let drillBackswing = "drill-backswing"         // "Backswing: 3 ft 13 cm · 5 ft 16 cm · …"
    static let drillStart = "drill-start"
    static let drillEdit = "drill-edit"
    static let drillRunFeet = "drill-run-feet"
    static let drillRunPutt = "drill-run-putt"
    static let drillRunWhere = "drill-run-where"
    static let drillRunStatus = "drill-run-status"
    static let drillPause = "drill-pause"
    static let drillSkip = "drill-skip"
    static let drillEnd = "drill-end"
    static let drillAddSet = "drill-add-set"
    static let drillRounds = "drill-rounds"
    static let drillName = "drill-name"
    static let drillSave = "drill-save"
    static let drillDelete = "drill-delete"
    static func drillRowTempo(_ index: Int) -> String { "drill-row-tempo-\(index)" }   // a distance's tempo menu
    static let drillSetAllTempo = "drill-set-all-tempo"   // "Set every distance to…"
    static let drillRunTempo = "drill-run-tempo"          // the putt in play's tempo line

    // Kept as "slider-readout-…" for UI-test stability even though the control is now
    // a numeric field (see ControlFlowUITests). Identifies the value TextField.
    static func sliderReadout(_ param: Param) -> String { "slider-readout-\(param)" }
}
