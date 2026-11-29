//
//  TurtleSonicApp.swift
//  TurtleSonic
//
//  Created by Lyndsey Wilson on 8/11/26.
//

import SwiftUI

@main
struct TurtleSonicApp: App {
    // Owns the app's NSStatusItem/NSPopover for its whole lifetime; see
    // AppDelegate.swift for why a manually-managed status item replaces
    // MenuBarExtra here. `Settings` below is an otherwise-unused, invisible
    // scene that exists only because `App` requires at least one `Scene`.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
