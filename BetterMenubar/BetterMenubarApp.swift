//
//  BetterMenubarApp.swift
//  BetterMenubar
//
//  Created by Haidar Mehsen on 07/03/2026.
//

import SwiftUI

@main
struct BetterMenubarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
