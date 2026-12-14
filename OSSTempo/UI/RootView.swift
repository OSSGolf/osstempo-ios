//
//  RootView.swift
//  OSSTempo
//
//  The app is NOT gated on a live Bluetooth connection: the configuration library is
//  the local source of truth and is always the home. Connection is a visible,
//  non-blocking affordance surfaced inside each tab (a tappable status chip
//  → ConnectionSheet). Two tabs: Practice (the configuration library and its editor) and
//  Training (drills of putts at set distances, TrainingView). This view is the backdrop, tint,
//  the tabs, and the scene-phase safety net (background mid-drag must strand nothing).
//

import SwiftUI

struct RootView: View {
    let controller: TempoController
    let drills: DrillRunner
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Theme.backdrop.ignoresSafeArea()
            TabView {
                Tab("Practice", systemImage: "slider.horizontal.3") {
                    ConfigurationsView(controller: controller)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Tab("Training", systemImage: "figure.golf") {
                    TrainingView(controller: controller, drills: drills)
                }
            }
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
