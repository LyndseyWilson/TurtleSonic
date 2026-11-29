//
//  LaunchAtLogin.swift
//  TurtleSonic
//
//  "Start at login", backed by `SMAppService.mainApp` (the system's own Login Items
//  list). The system, not settings.json, is the source of truth: the user can also
//  remove TurtleSonic in System Settings > General > Login Items, so the state is
//  always read back from `SMAppService` rather than remembered.
//

import Foundation
import OSLog
import ServiceManagement

@MainActor
enum LaunchAtLogin {
    private static let logger = Logger(subsystem: "com.TurtleSonic.TurtleSonic", category: "LaunchAtLogin")

    /// True only when the app is registered and approved to start at login.
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Registers or unregisters the app, and returns the resulting real state so the
    /// caller can put its switch back if the system refused.
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled { try service.register() }
            } else if service.status != .notRegistered && service.status != .notFound {
                try service.unregister()
            }
        } catch {
            logger.error("Could not \(enabled ? "enable" : "disable", privacy: .public) start at login: \(error.localizedDescription, privacy: .public)")
        }
        if enabled && service.status == .requiresApproval {
            // Registered, but the user must allow it in System Settings.
            SMAppService.openSystemSettingsLoginItems()
        }
        return isEnabled
    }
}
