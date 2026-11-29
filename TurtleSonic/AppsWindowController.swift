//
//  AppsWindowController.swift
//  TurtleSonic
//
//  Owns the single, reusable "Include / Exclude Apps" window. TurtleSonic is an
//  `LSUIElement` agent that is normally not the active app, so `show()` activates the
//  app before ordering the window front; re-opening focuses the existing window instead
//  of creating a second one, and closing the window only hides it (it never quits the
//  app -- `AppDelegate` also opts out of terminate-after-last-window-closed).
//
//  This window is independent of the popover's global click monitor: that monitor is
//  installed only while the popover is shown, and only sees clicks delivered to *other*
//  apps. Clicking in this window (our own app) never triggers it, and the menu item that
//  opens the window closes the popover first.
//

import AppKit
import SwiftUI

@MainActor
final class AppsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    let model: AppsManagerModel

    init(model: AppsManagerModel) {
        self.model = model
    }

    func show() {
        let window = window ?? makeWindow()
        self.window = window

        model.windowDidOpen()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Include / Exclude Apps"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 460, height: 420)
        window.contentViewController = NSHostingController(
            rootView: AppsManagerView(model: model).preferredColorScheme(.dark)
        )
        window.setContentSize(NSSize(width: 520, height: 600))
        window.center()
        window.delegate = self
        return window
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        model.windowDidClose()
    }
}
