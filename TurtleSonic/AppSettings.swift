//
//  AppSettings.swift
//  TurtleSonic
//
//  A small on-disk JSON settings file at
//  ~/Library/Preferences/TurtleSonic/settings.json, loaded lazily. The
//  `AppSettings` value type itself (and its tolerant decoding) lives in
//  TurtleSonicCore/AppSettingsModel.swift so it can be unit tested.
//
//  Writes are immediate for rare changes (Logging switch, Include/Exclude
//  overrides) but DEBOUNCED for saved volumes, which change on every slider
//  tick while dragging: `flush()` writes any pending change at once and is
//  called from `applicationWillTerminate`, so the final value is never lost.
//

import Foundation
import OSLog

/// Loads/saves `AppSettings` to `~/Library/Preferences/TurtleSonic/settings.json`.
/// A single `@MainActor` singleton, since all call sites (the menu bar item,
/// the mixer, the Include/Exclude window) already run on the main actor.
@MainActor
final class AppSettingsStore {
    static let shared = AppSettingsStore()

    private(set) var settings: AppSettings

    private let fileURL: URL
    private var pendingSaveTask: Task<Void, Never>?
    private var hasUnsavedChanges = false
    private static let volumeSaveDebounce: Duration = .milliseconds(500)
    private let logger = Logger(subsystem: "com.TurtleSonic.TurtleSonic", category: "AppSettingsStore")

    private init() {
        let directoryURL = Self.preferencesDirectoryURL()
        fileURL = directoryURL.appendingPathComponent("settings.json")
        settings = Self.load(from: fileURL, logger: logger)
    }

    /// Persists a full replacement settings value to disk immediately.
    func update(_ newSettings: AppSettings) {
        settings = newSettings
        save()
    }

    /// Convenience for the common case of flipping a single flag.
    func setLoggingEnabled(_ enabled: Bool) {
        settings.loggingEnabled = enabled
        save()
    }

    /// Records the user's gain for an app. Unity removes the entry. `keys` are the
    /// app's `AppKey.candidates` (most specific first): the value is stored under the
    /// first and stale entries under the others are dropped. Debounced -- see header.
    func setVolume(_ gain: Float, forKeys keys: [String]) {
        guard let primary = keys.first else { return }
        var volumes = settings.appVolumes
        for key in keys.dropFirst() { volumes.removeValue(forKey: key) }
        volumes = GainRestorePlanner.updatedVolumes(volumes, settingGain: gain, forKey: primary)
        guard volumes != settings.appVolumes else { return }
        settings.appVolumes = volumes
        scheduleSave()
    }

    /// Sets (or, for `.auto`, removes) an app's override. Saved immediately.
    func setOverride(_ override: AppOverride, forKeys keys: [String]) {
        var updated = settings
        updated.applyOverride(override, forKeys: keys)
        guard updated.appOverrides != settings.appOverrides else { return }
        settings = updated
        save()
    }

    func resetAllOverrides() {
        guard !settings.appOverrides.isEmpty else { return }
        settings.appOverrides = [:]
        save()
    }

    /// Writes any change still waiting on the volume debounce. Call on app termination.
    func flush() {
        guard hasUnsavedChanges else { return }
        save()
    }

    private func scheduleSave() {
        hasUnsavedChanges = true
        pendingSaveTask?.cancel()
        pendingSaveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.volumeSaveDebounce)
            guard !Task.isCancelled, let self else { return }
            self.save()
        }
    }

    // MARK: - Disk I/O

    private static func preferencesDirectoryURL() -> URL {
        let libraryURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return libraryURL.appendingPathComponent("Preferences/TurtleSonic", isDirectory: true)
    }

    private static func load(from fileURL: URL, logger: Logger) -> AppSettings {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && error.code == NSFileReadNoSuchFileError {
            // Expected on first launch (or after a fresh install): no
            // settings.json has ever been written yet. Not an error.
            return AppSettings()
        } catch {
            // Anything else (permissions, a sandbox/container path mismatch,
            // a directory where a file was expected, etc.) is unexpected and
            // otherwise silent -- log it so a "the toggle won't stick" report
            // is diagnosable from Console.app instead of another guess.
            logger.error("Failed to read settings.json at \(fileURL.path, privacy: .public): \(error.localizedDescription, privacy: .public); using defaults")
            return AppSettings()
        }

        guard let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            logger.error("Failed to decode settings.json at \(fileURL.path, privacy: .public); using defaults")
            return AppSettings()
        }
        return decoded
    }

    private func save() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        hasUnsavedChanges = false
        do {
            let directoryURL = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(settings)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logger.error("Failed to persist settings.json: \(error.localizedDescription, privacy: .public)")
        }
    }
}
