//
//  FileLogger.swift
//  TurtleSonic
//
//  Appends formatted log lines to ~/Library/Logs/TurtleSonic/TurtleSonic.log
//  when the user has turned on file logging (`AppSettings.loggingEnabled`).
//  This is a genuine on/off gate: while disabled, `appendIfEnabled` does
//  nothing at all -- no directory or file is created, no disk I/O happens.
//  A single append-only file is fine for this app's current scope; no
//  rotation or size-capping.
//

import Foundation

@MainActor
final class FileLogger {
    static let shared = FileLogger()

    private var fileHandle: FileHandle?
    private let dateFormatter: ISO8601DateFormatter

    private init() {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        dateFormatter = formatter
    }

    /// Appends a single human-readable line -- `timestamp [LEVEL] [category] message` --
    /// if (and only if) file logging is currently enabled. A complete no-op,
    /// with zero disk I/O, when it's disabled.
    func appendIfEnabled(level: String, category: String, message: String) {
        guard AppSettingsStore.shared.settings.loggingEnabled else { return }
        let timestamp = dateFormatter.string(from: Date())
        let line = "\(timestamp) [\(level)] [\(category)] \(message)\n"
        append(line)
    }

    // MARK: - Disk I/O

    private static func logFileURL() -> URL {
        let libraryURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return libraryURL.appendingPathComponent("Logs/TurtleSonic", isDirectory: true)
            .appendingPathComponent("TurtleSonic.log", isDirectory: false)
    }

    private func append(_ line: String) {
        guard let data = line.data(using: .utf8) else { return }
        do {
            let handle = try openHandleIfNeeded()
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            // Deliberately not routed through AppLogger/os.Logger here to avoid a
            // recursive file-logging attempt; Console.app logging is unaffected
            // either way. Drop the stale handle so the next call retries from scratch.
            fileHandle = nil
        }
    }

    private func openHandleIfNeeded() throws -> FileHandle {
        if let fileHandle { return fileHandle }

        let fileURL = Self.logFileURL()
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }

        let handle = try FileHandle(forWritingTo: fileURL)
        fileHandle = handle
        return handle
    }
}
