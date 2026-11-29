//
//  AppSettingsModel.swift
//  TurtleSonic
//
//  The persisted settings value (see `AppSettingsStore` in the app target for the
//  on-disk handling) and the per-app override type. Pure data + tolerant decoding,
//  so it can be unit tested without touching disk.
//

import Foundation

/// How the user wants one app treated, regardless of automatic detection.
nonisolated enum AppOverride: String, Codable, CaseIterable, Sendable {
    /// Normal detection (classifier + "appears after its first sound").
    case auto
    /// Always list the app while it is running.
    case include
    /// Never list or mix the app. Wins over everything.
    case exclude
}

/// The full set of user-facing app settings, persisted as JSON.
///
/// Decoding is deliberately tolerant. A synthesized `Decodable` throws on any missing
/// key even when the property has a default, which would make the store discard the
/// whole file -- silently resetting e.g. the Logging switch -- the first time a new
/// field is added. Every field here is decoded with `decodeIfPresent` and falls back to
/// its default, so settings.json files written by older versions keep working.
nonisolated struct AppSettings: Codable, Equatable, Sendable {
    var loggingEnabled: Bool = false
    /// Saved per-app gain, keyed by `AppKey`. Only non-unity values are stored.
    var appVolumes: [String: Float] = [:]
    /// Non-`auto` overrides only, keyed by `AppKey`.
    var appOverrides: [String: AppOverride] = [:]

    init() {}

    private enum CodingKeys: String, CodingKey {
        case loggingEnabled, appVolumes, appOverrides
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        loggingEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .loggingEnabled)) ?? false
        appVolumes = (try? container.decodeIfPresent([String: Float].self, forKey: .appVolumes)) ?? [:]
        // Decoded as raw strings so one unknown/garbled value drops only that entry.
        let rawOverrides = (try? container.decodeIfPresent([String: String].self, forKey: .appOverrides)) ?? [:]
        appOverrides = rawOverrides.compactMapValues { raw in
            AppOverride(rawValue: raw).flatMap { $0 == .auto ? nil : $0 }
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(loggingEnabled, forKey: .loggingEnabled)
        try container.encode(appVolumes, forKey: .appVolumes)
        try container.encode(appOverrides.mapValues(\.rawValue), forKey: .appOverrides)
    }
}
