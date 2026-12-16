//
//  DiagnosticsView.swift
//  OSSTempo
//
//  Overflow-menu sheet: per-Param current value, its little-endian GATT encoding,
//  and the live connection state. A field instrument for hardware bring-up.
//

import SwiftUI

struct DiagnosticsView: View {
    let controller: TempoController
    @Environment(\.dismiss) private var dismiss

    private var state: AppState { controller.state }

    var body: some View {
        NavigationStack {
            List {
                Section("Connection") {
                    row("State", String(describing: state.connection))
                    row("Mode", ConfigurationPresentation.spokenMode(state.settings.mode))
                    row("Control", String(describing: state.control))
                    if let id = state.lastConnectedID {
                        row("Last device", id.raw.uuidString)
                    }
                    if case .connected = state.connection {
                        row("Firmware", state.firmwareVersion ?? "Not reported (older firmware)")
                        if let model = state.firmwareModel { row("Board", model) }
                    }
                }
                Section("Characteristics") {
                    ForEach(Param.allCases, id: \.self) { param in
                        charRow(param)
                    }
                }
            }
            .navigationTitle("Diagnostics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }

    private func charRow(_ param: Param) -> some View {
        let value = state.settings.value(for: param, control: state.control, flip: state.flip,
                                         autoOff: state.autoOffMinutes) ?? 0
        let bytes = [UInt8](GATTCodec.encode(param, value))
        let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(describing: param)).font(Fonts.label(.subheadline, weight: .medium))
                Text("0x\(param.tail) · \(param.width == .u16 ? "u16" : "u8")")
                    .font(.caption2).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(value)").font(Fonts.readout(15)).monospacedDigit()
                Text(hex).font(Fonts.readoutRegular(12)).foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(value).font(Fonts.readoutRegular(13)).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}
