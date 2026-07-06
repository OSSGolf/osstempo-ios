//
//  RootView.swift
//  OSSTempo
//
//  Top-level switch on connection state, the global error banner, and the
//  scene-phase safety net (background mid-drag must strand nothing).
//

import SwiftUI

struct RootView: View {
    let controller: TempoController
    @Environment(\.scenePhase) private var scenePhase

    private var state: AppState { controller.state }

    var body: some View {
        ZStack {
            Theme.backdrop.ignoresSafeArea()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(Theme.green)
        .preferredColorScheme(.dark)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                controller.forceClearPreview()
                controller.flushPendingConfigSave()   // persist any just-tuned value before suspend
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch state.connection {
        case .needsPriming:
            PrimingView(controller: controller)
        case .syncing, .connected:
            ConfigurationsView(controller: controller)
        default:
            ConnectView(controller: controller)
        }
    }
}
