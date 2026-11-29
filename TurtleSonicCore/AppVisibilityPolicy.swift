//
//  AppVisibilityPolicy.swift
//  TurtleSonic
//
//  Pure decision logic shared by the process monitor, the mixer coordinator and the
//  Include/Exclude window: app identity keys, override resolution, and the "should we
//  restore a saved volume" planner.
//

import Foundation

/// Stable identity used to persist per-app settings: the bundle ID when there is one,
/// otherwise the app's bundle path (or any other stable group key).
nonisolated enum AppKey {
    static func make(bundleID: String?, path: String?) -> String? {
        if let bundleID, !bundleID.isEmpty { return bundleID }
        if let path, !path.isEmpty { return path }
        return nil
    }

    /// Every key an app may have been stored under, most specific first. Lookups try
    /// all of them so an entry saved by path still matches after the app gains a
    /// bundle ID (or vice versa).
    static func candidates(bundleID: String?, path: String?) -> [String] {
        var keys: [String] = []
        if let bundleID, !bundleID.isEmpty { keys.append(bundleID) }
        if let path, !path.isEmpty { keys.append(path) }
        return keys
    }
}

nonisolated extension AppSettings {
    func override(bundleID: String?, path: String?) -> AppOverride {
        for key in AppKey.candidates(bundleID: bundleID, path: path) {
            if let value = appOverrides[key] { return value }
        }
        return .auto
    }

    /// Sets (or, for `.auto`, removes) an override. `keys` are an app's `AppKey.candidates`:
    /// every one is cleared first so a stale entry under another key can't linger, then the
    /// value is stored under the first (most specific) key.
    mutating func applyOverride(_ override: AppOverride, forKeys keys: [String]) {
        guard let primary = keys.first else { return }
        for key in keys { appOverrides.removeValue(forKey: key) }
        if override != .auto { appOverrides[primary] = override }
    }

    func savedVolume(bundleID: String?, path: String?) -> Float? {
        for key in AppKey.candidates(bundleID: bundleID, path: path) {
            if let value = appVolumes[key] { return value }
        }
        return nil
    }
}

nonisolated enum AppVisibilityPolicy {

    enum Reason: Equatable, Sendable {
        case excluded
        case included
        case autoClassified(String)
        case autoProducedSound
        case autoHidden
    }

    struct Decision: Equatable, Sendable {
        let isShown: Bool
        let reason: Reason
    }

    /// Whether a RUNNING app group appears in the popover. Exclude beats everything;
    /// Include beats auto-detection; for Auto, a positive classifier verdict or the
    /// sticky "has produced sound while running" flag shows the app.
    static func decide(
        override: AppOverride,
        verdict: AudioCapabilityVerdict,
        hasProducedSound: Bool
    ) -> Decision {
        switch override {
        case .exclude:
            return Decision(isShown: false, reason: .excluded)
        case .include:
            return Decision(isShown: true, reason: .included)
        case .auto:
            if case let .audioCapable(reason) = verdict {
                return Decision(isShown: true, reason: .autoClassified(reason))
            }
            if hasProducedSound {
                return Decision(isShown: true, reason: .autoProducedSound)
            }
            return Decision(isShown: false, reason: .autoHidden)
        }
    }

    /// What Auto currently decides for an app that is not running / has not made a
    /// sound yet (for the "Auto: ..." caption in the management window).
    static func autoCaption(for verdict: AudioCapabilityVerdict) -> String {
        verdict.isAudioCapable ? "Auto: shown" : "Auto: shown after it plays sound"
    }
}

nonisolated enum GainMath {
    /// Gains within this distance of 1.0 are treated as exactly unity.
    static let unityTolerance: Float = 0.02

    static func snapped(_ gain: Float) -> Float {
        abs(gain - 1.0) <= unityTolerance ? 1.0 : gain
    }

    static func isUnity(_ gain: Float) -> Bool {
        snapped(gain) == 1.0
    }
}

/// Decides which saved volumes should be (re)applied when the visible app list changes.
nonisolated enum GainRestorePlanner {

    struct Candidate: Equatable, Sendable {
        let groupKey: String
        /// The saved gain for this app (looked up by the caller), if any.
        let savedGain: Float?
        /// True if the mixer already has a live tap for this group.
        let hasActiveTap: Bool
    }

    struct Restore: Equatable, Sendable {
        let groupKey: String
        let gain: Float
    }

    /// Restores every visible app whose saved gain is non-unity and which has no live
    /// tap yet. Excluded apps never reach this function (they are not visible), so a
    /// saved gain is not applied while an app is excluded. Apps whose tap could not be
    /// created earlier (no audio process object yet) are retried on every call, which
    /// is how a saved gain gets applied "as soon as the app has something to tap".
    static func plan(_ candidates: [Candidate]) -> [Restore] {
        candidates.compactMap { candidate in
            guard let saved = candidate.savedGain, !GainMath.isUnity(saved), !candidate.hasActiveTap else {
                return nil
            }
            return Restore(groupKey: candidate.groupKey, gain: saved)
        }
    }

    /// The settings mutation for a gain the user just set: unity removes the entry,
    /// anything else stores the (snapped) value.
    static func updatedVolumes(
        _ volumes: [String: Float],
        settingGain gain: Float,
        forKey key: String
    ) -> [String: Float] {
        var result = volumes
        let snapped = GainMath.snapped(gain)
        if snapped == 1.0 {
            result.removeValue(forKey: key)
        } else {
            result[key] = snapped
        }
        return result
    }
}
