//
//  AppLogger.swift
//  TurtleSonic
//
//  Thin wrapper around `os.Logger` that mirrors its `debug`/`info`/`error`
//  API but additionally appends the same line to `FileLogger` when the user
//  has turned on file logging (`AppSettings.loggingEnabled`, toggled via the
//  menu bar's "Logging" item). Console.app/os.Logger behavior is entirely
//  unchanged -- every message is still logged with `.public` privacy exactly
//  as before; the file write is strictly additive and gated separately by
//  `AppSettingsStore`.
//
//  Values that call sites previously interpolated directly into `os.Logger`
//  calls with explicit `privacy: .public` annotations are now built as plain
//  Swift strings before being handed to `osLogger`, since a single
//  already-public string interpolated as a whole is functionally identical
//  in Console.app's rendered output.
//

import Foundation
import OSLog

@MainActor
struct AppLogger {
    private let osLogger: Logger
    private let category: String

    init(subsystem: String, category: String) {
        osLogger = Logger(subsystem: subsystem, category: category)
        self.category = category
    }

    func debug(_ message: String) {
        osLogger.debug("\(message, privacy: .public)")
        FileLogger.shared.appendIfEnabled(level: "DEBUG", category: category, message: message)
    }

    func info(_ message: String) {
        osLogger.info("\(message, privacy: .public)")
        FileLogger.shared.appendIfEnabled(level: "INFO", category: category, message: message)
    }

    func error(_ message: String) {
        osLogger.error("\(message, privacy: .public)")
        FileLogger.shared.appendIfEnabled(level: "ERROR", category: category, message: message)
    }
}
