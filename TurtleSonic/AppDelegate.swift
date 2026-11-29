//
//  AppDelegate.swift
//  TurtleSonic
//
//  Owns the app's single `NSStatusItem` for its entire lifetime and
//  implements the standard AppKit pattern for a status item that behaves
//  differently on left- vs. right-click:
//
//   - Left click toggles an `NSPopover` hosting the existing SwiftUI
//     `ContentView` (the same content/sizing previously shown by
//     `MenuBarExtra(.window)`).
//   - Right click shows a native `NSMenu` (About, Start at Login and Logging
//     switches, Include/Exclude Apps, Quit).
//
//  SwiftUI's `MenuBarExtra` has no first-party way to distinguish a primary
//  (left) click from a secondary (right/control) click — attempting to
//  intercept clicks with an `NSViewRepresentable` overlay does not work,
//  because `NSStatusBarButton` consumes mouse events via its own tracking
//  mechanism before standard AppKit hit-testing ever reaches a SwiftUI-
//  hosted subview. Manually managing an `NSStatusItem` (the same object
//  `MenuBarExtra` creates internally) is the documented, reliable way to get
//  this behavior.
//
//  Right-click menu display uses the well-documented (non-deprecated)
//  "assign `menu`, `performClick`, clear on close" idiom: `NSStatusItem`
//  shows its `menu` automatically on click when one is assigned, so the
//  menu is set only for the duration of that single click via
//  `NSStatusBarButton.performClick(_:)`, then cleared in
//  `NSMenuDelegate.menuDidClose(_:)` so later left-clicks aren't swallowed
//  by a lingering assigned menu. (`NSStatusItem.popUpMenu(_:)` was
//  considered but is deprecated since macOS 10.14, so this app avoids it in
//  favor of the still fully-supported `menu`/`performClick` combination.)
//

import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    /// Global mouse-down monitor, installed only while the popover is shown (see
    /// `togglePopover`). Needed because `.transient` only reliably auto-dismisses
    /// for clicks that reach *this* app; TurtleSonic is an `LSUIElement` agent that
    /// is usually not the active app, so clicks on the desktop, another app's window
    /// or another app's menu bar item never get to it.
    private var outsideClickMonitor: Any?
    /// Local counterpart of `outsideClickMonitor`: sees clicks and key presses delivered
    /// to this app (e.g. the Include/Exclude window, Esc), installed only while the
    /// popover is shown.
    private var localDismissMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?
    /// Diagnostic observers (menu tracking, app/window activation); see `installDiagnostics`.
    private var diagnosticObservers: [NSObjectProtocol] = []
    private let logger = AppLogger(subsystem: "com.TurtleSonic.TurtleSonic", category: "Popover")
    private let processMonitor = AudioProcessMonitor()
    private let mixerEngine = AudioMixerEngine()
    private let systemVolume = SystemVolumeController()
    private let micMonitor = MicrophoneUsageMonitor()
    private let micDot = MicActiveDotView(frame: .zero)
    private let quitMenuDelegate = QuitMenuDelegate()
    private var appsWindowController: AppsWindowController!
    private let aboutWindowController = AboutWindowController()

    private static func micTooltip(inUse: Bool) -> String {
        inUse ? "Microphone in use" : "Microphone not in use"
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Tooltips (the menu bar icon's mic status, the disabled-slider hints) appear
        // after the pointer rests 1 second.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 1000])

        // Start observing immediately at launch (rather than waiting for the
        // popover to be opened) so the list is already live when the user
        // clicks the menu bar icon.
        // Starts the mixer's default-output-device listener; it creates no taps
        // of its own until the user moves a slider or a saved volume is restored
        // (see AudioMixerEngine's lazy-tap-creation note).
        mixerEngine.start()
        // Master output/mic volume: tracks the default devices and external changes
        // (volume keys, System Settings) from launch, so the sliders are current when
        // the popover opens.
        systemVolume.start()

        appsWindowController = AppsWindowController(
            model: AppsManagerModel(store: AppSettingsStore.shared, monitor: processMonitor)
        )

        // Load the user's Include/Exclude overrides before the first list refresh, and
        // keep the monitor in sync when the management window edits them.
        processMonitor.applySettings(AppSettingsStore.shared.settings)
        appsWindowController.model.onSettingsChanged = { [weak self] settings in
            self?.processMonitor.applySettings(settings)
        }
        // Reconcile the mixer against every list change here (not in a SwiftUI view),
        // so saved volumes are restored at launch while the popover has never been opened.
        processMonitor.onAppsChanged = { [weak self] apps in
            self?.appsDidChange(apps)
        }
        processMonitor.start()

        popover = NSPopover()
        // Matches ContentView's own `.frame(width: 300, height: 420)`.
        popover.contentSize = NSSize(width: 300, height: 420)
        // `.applicationDefined` + no animation, so a status item click always toggles
        // the popover instantly and deterministically. With `.transient`, AppKit closes
        // the popover on the click's mouse-down, so the click's own action (on mouse-up)
        // saw it as closed and reopened it; and the open/close animations left
        // `isShown` ambiguous, so rapid clicks were dropped. Dismissal (outside click,
        // Esc, app deactivation) is handled explicitly in `installDismissHandlers`.
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.delegate = self
        installDiagnostics()
        popover.contentViewController = NSHostingController(
            rootView: ContentView(processMonitor: processMonitor, mixerEngine: mixerEngine, systemVolume: systemVolume)
                .preferredColorScheme(.dark)
        )

        // `MenuBarIcon` is a wide ~2:1 (34×18pt) asset, not a square SF Symbol.
        // `.squareLength` forces the button into a square frame equal to the
        // status bar's thickness, which clips a non-square image instead of
        // letting it lay out at its own aspect ratio. `.variableLength` sizes
        // the button's width to its content instead, so the full icon lays
        // out at the menu bar's fixed height without being squeezed into a
        // square frame.
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            let icon = NSImage(named: "MenuBarIcon")
            icon?.isTemplate = true
            icon?.accessibilityDescription = "TurtleSonic"
            button.image = icon
            // Explicit (matches the `NSButton` default, but stated here so the
            // full, un-cropped icon is guaranteed rather than relying on the
            // default staying unchanged): scale the image down to fit the
            // button's frame while preserving its aspect ratio, never cropping.
            button.imageScaling = .scaleProportionallyDown
            button.action = #selector(statusItemButtonClicked)
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])

            // Green dot just under the turtle's head while any other app is capturing
            // microphone input (e.g. the user is on a call). The icon is centered in
            // the button and is 34x18pt with the head at its right; the offsets below
            // were chosen from the artwork's pixels so the dot sits in the empty space
            // under the head, beside the front leg (+x = right, +y = down). They are
            // the original 42x22pt icon's offsets (14.5, 5.5) scaled by 0.8.
            micDot.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(micDot)
            NSLayoutConstraint.activate([
                micDot.widthAnchor.constraint(equalToConstant: MicActiveDotView.diameter),
                micDot.heightAnchor.constraint(equalToConstant: MicActiveDotView.diameter),
                micDot.centerXAnchor.constraint(equalTo: button.centerXAnchor, constant: 11.6),
                micDot.centerYAnchor.constraint(equalTo: button.centerYAnchor, constant: 4.4),
            ])
            button.toolTip = Self.micTooltip(inUse: false)
            micMonitor.onChange = { [weak self] inUse in
                self?.micDot.isHidden = !inUse
                self?.statusItem.button?.toolTip = Self.micTooltip(inUse: inUse)
                self?.statusItem.button?.setAccessibilityValue(inUse ? "Microphone in use" : nil)
            }
            micMonitor.start()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Clean teardown of every live tap, the mixing aggregate device/IOProc,
        // and the default-output-device listener -- Core Audio process taps and
        // aggregate devices are real system resources that should not be left
        // dangling when the app quits.
        mixerEngine.stop()
        systemVolume.stop()
        micMonitor.stop()
        // Write any saved volume still waiting on the debounce.
        AppSettingsStore.shared.flush()
    }

    /// The Include/Exclude window closing must never quit this menu bar agent.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Runs on every recompute of the visible app list: releases taps for apps that
    /// left it (quit, or newly excluded), then restores saved volumes for visible apps
    /// that have none applied yet. An app whose saved gain could not be applied (no
    /// audio process object yet) is simply retried on the next recompute.
    private func appsDidChange(_ apps: [SoundProducingApp]) {
        mixerEngine.syncActiveGroups(apps)

        let settings = AppSettingsStore.shared.settings
        let candidates = apps.map { app in
            GainRestorePlanner.Candidate(
                groupKey: app.id,
                savedGain: settings.savedVolume(bundleID: app.bundleID, path: app.keyPath),
                hasActiveTap: mixerEngine.hasActiveTap(forGroupKey: app.id)
            )
        }
        for restore in GainRestorePlanner.plan(candidates) {
            guard let app = apps.first(where: { $0.id == restore.groupKey }) else { continue }
            mixerEngine.setGain(restore.gain, forGroupKey: restore.groupKey, memberPIDs: app.memberPIDs)
        }
    }

    @objc fileprivate func showAppsWindow() {
        appsWindowController.show()
    }

    @objc fileprivate func showAboutWindow() {
        aboutWindowController.show()
    }

    @objc private func statusItemButtonClicked() {
        switch NSApp.currentEvent?.type {
        case .rightMouseUp:
            showQuitMenu()
        default:
            togglePopover()
        }
    }

    private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            closePopover(reason: "status item click")
        } else {
            // Become the active app first so the popover's window can become key.
            // `activate()` is cooperative and may not complete until the user's first
            // click in the popover; that late activation cancelled the device
            // dropdown the moment it opened. `ignoringOtherApps: true` activates now.
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            logger.info("Popover shown (appActive=\(NSApp.isActive))")
            installDismissHandlers()
        }
    }

    /// Closes immediately (no animation) and tears down the dismiss handlers.
    private func closePopover(reason: String) {
        logger.info("Popover closing: \(reason) (appActive=\(NSApp.isActive), keyWindow=\(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "none"))")
        popover.close()
        removeDismissHandlers()
    }

    /// Dismissal for the `.applicationDefined` popover: clicks in other apps, clicks in
    /// this app's other windows, Esc, and the app losing focus. A click on the status
    /// item itself is deliberately NOT a dismissal -- its action toggles the popover.
    private func installDismissHandlers() {
        removeDismissHandlers()
        // Global monitors only observe events delivered to OTHER apps and need no
        // special permission for mouse events. The handler runs on the main thread.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.closePopover(reason: "global mouse-down in another app")
            }
        }
        localDismissMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        ) { [weak self] event in
            guard let self, self.popover.isShown else { return event }
            if event.type == .keyDown {
                // Esc
                if event.keyCode == 53 {
                    self.closePopover(reason: "Esc key")
                    return nil
                }
                return event
            }
            // Only a click in one of this app's regular (titled) windows, such as the
            // Include/Exclude window, dismisses. Clicks in the popover, on the status
            // item, or in popup menus belonging to either pass through untouched.
            if let window = event.window, window.styleMask.contains(.titled) {
                self.closePopover(reason: "click in titled window '\(window.title)'")
            }
            return event
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.closePopover(reason: "app resigned active")
            }
        }
    }

    private func removeDismissHandlers() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        if let monitor = localDismissMonitor {
            NSEvent.removeMonitor(monitor)
            localDismissMonitor = nil
        }
        if let observer = resignActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            resignActiveObserver = nil
        }
    }

    /// Diagnostics for the "device dropdown closes the moment it opens" report: logs
    /// every menu tracking start/end and app/key-window change with the popover state,
    /// so the log shows exactly what ends the menu and how soon after it began.
    private func installDiagnostics() {
        let center = NotificationCenter.default
        func log(_ name: Notification.Name, _ label: String) -> NSObjectProtocol {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    var detail = ""
                    if let menu = note.object as? NSMenu {
                        detail = " menu='\(menu.title)' items=\(menu.numberOfItems)"
                    } else if let window = note.object as? NSWindow {
                        detail = " window=\(type(of: window))"
                    }
                    self.logger.info("\(label)\(detail) (popoverShown=\(self.popover.isShown), appActive=\(NSApp.isActive))")
                }
            }
        }
        diagnosticObservers = [
            log(NSMenu.didBeginTrackingNotification, "Menu began tracking"),
            log(NSMenu.didEndTrackingNotification, "Menu ended tracking"),
            log(NSApplication.didBecomeActiveNotification, "App became active"),
            log(NSApplication.didResignActiveNotification, "App resigned active"),
            log(NSWindow.didBecomeKeyNotification, "Window became key"),
            log(NSWindow.didResignKeyNotification, "Window resigned key"),
        ]
    }

    // MARK: - NSPopoverDelegate

    /// Fires however the popover closed, so the handlers never outlive the popover.
    func popoverDidClose(_ notification: Notification) {
        removeDismissHandlers()
    }

    private func showQuitMenu() {
        guard let button = statusItem.button else { return }
        // Never show the menu on top of an open popover. Closed instantly (no
        // animation) so the menu never opens while the popover is mid-close.
        if popover.isShown {
            closePopover(reason: "right-click quit menu")
        }
        let menu = QuitMenu.make(target: self)
        menu.delegate = quitMenuDelegate
        quitMenuDelegate.onClose = { [weak self] in
            self?.statusItem.menu = nil
        }
        statusItem.menu = menu
        button.performClick(nil)
    }

    /// Fired by the `AccentSwitch` in the "Logging" row when the user flips it.
    /// `sender.isOn` already reflects the switch's *new* state by the time this
    /// fires, so this just persists it. `fileprivate` (rather than `private`) so
    /// `QuitMenu.make(target:)`, a separate top-level type in this same file, can
    /// reference it via `#selector`.
    @objc fileprivate func loggingSwitchToggled(_ sender: AccentSwitch) {
        AppSettingsStore.shared.setLoggingEnabled(sender.isOn)
    }

    /// Fired by the "Start at Login" switch. The system may refuse (or want the user's
    /// approval in System Settings), so the switch is set to the real resulting state.
    @objc fileprivate func launchAtLoginSwitchToggled(_ sender: AccentSwitch) {
        sender.isOn = LaunchAtLogin.setEnabled(sender.isOn)
    }
}

/// Builds the right-click context menu shown on the menu bar icon. Because
/// TurtleSonic is an `LSUIElement` (agent) app with no Dock icon and no
/// application menu, this is the app's only Quit affordance, and where the
/// "Start at Login" and "Logging" switches live.
enum QuitMenu {
    static func make(target: AppDelegate) -> NSMenu {
        let menu = NSMenu()

        let aboutItem = NSMenuItem(
            title: "About TurtleSonic",
            action: #selector(AppDelegate.showAboutWindow),
            keyEquivalent: ""
        )
        aboutItem.target = target
        menu.addItem(aboutItem)

        menu.addItem(.separator())

        // Rebuilt fresh on every right-click, so each switch always reflects the
        // current state (the persisted Logging setting; the system's Login Items)
        // rather than a stale launch-time value. The `title` is kept for
        // accessibility/fallback even though a custom `view` supplies the content.
        let launchItem = NSMenuItem()
        launchItem.title = "Start at Login"
        launchItem.view = ToggleMenuItemView(
            title: "Start at Login",
            isOn: LaunchAtLogin.isEnabled,
            target: target,
            action: #selector(AppDelegate.launchAtLoginSwitchToggled(_:))
        )
        menu.addItem(launchItem)

        let loggingItem = NSMenuItem()
        loggingItem.title = "Logging"
        loggingItem.view = ToggleMenuItemView(
            title: "Logging",
            isOn: AppSettingsStore.shared.settings.loggingEnabled,
            target: target,
            action: #selector(AppDelegate.loggingSwitchToggled(_:))
        )
        menu.addItem(loggingItem)

        let manageItem = NSMenuItem(
            title: "Include / Exclude Apps…",
            action: #selector(AppDelegate.showAppsWindow),
            keyEquivalent: ""
        )
        manageItem.target = target
        menu.addItem(manageItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit TurtleSonic",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = NSApp
        menu.addItem(quitItem)

        return menu
    }
}

/// Clears `NSStatusItem.menu` once the momentarily-assigned quit menu closes,
/// so a lingering assigned menu doesn't swallow the next left-click.
private final class QuitMenuDelegate: NSObject, NSMenuDelegate {
    var onClose: (() -> Void)?

    func menuDidClose(_ menu: NSMenu) {
        onClose?()
    }
}
