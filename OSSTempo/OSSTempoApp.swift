//
//  OSSTempoApp.swift
//  OSSTempo
//
//  App entry point. Builds the controller and the drill runner from AppEnvironment and injects them.
//

import SwiftUI

@main
struct OSSTempoApp: App {
    @State private var controller: TempoController
    @State private var drills: DrillRunner

    init() {
        let (controller, drills) = AppEnvironment.makeApp()
        _controller = State(initialValue: controller)
        _drills = State(initialValue: drills)
    }

    var body: some Scene {
        WindowGroup {
            RootView(controller: controller, drills: drills)
                .transaction { if AppEnvironment.isUITest { $0.disablesAnimations = true; $0.animation = nil } }
        }
    }
}
