//
//  RootView.swift
//  OSSTempo
//
//  The app is NOT gated on a live Bluetooth connection: the configuration library is
//  the local source of truth and is always the home. Connection is a visible,
//  non-blocking affordance surfaced inside ConfigurationsView (a tappable status chip
//  → ConnectionSheet). This view is just the backdrop, tint, and the scene-phase
//  safety net (background mid-drag must strand nothing).
//

import SwiftUI

struct RootView: View {
    let controller: TempoController
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Theme.backdrop.ignoresSafeArea()
            ConfigurationsView(controller: controller)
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
}
