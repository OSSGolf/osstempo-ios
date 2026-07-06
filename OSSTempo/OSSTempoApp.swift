//
//  OSSTempoApp.swift
//  OSSTempo
//
//  App entry point. Builds the controller from AppEnvironment and injects it.
//

import SwiftUI

@main
struct OSSTempoApp: App {
    @State private var controller = AppEnvironment.makeController()

    var body: some Scene {
        WindowGroup {
            RootView(controller: controller)
        }
    }
}
