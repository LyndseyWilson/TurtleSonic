//
//  ManagedApp.swift
//  TurtleSonic
//
//  One row of the Include/Exclude window, plus the pure logic that merges the three
//  sources of rows so the window can never disagree with the popover:
//   - apps found by scanning the installed-apps folders,
//   - every app group the process monitor has resolved from the Core Audio process list
//     (this is what the popover is built from, including nested/agent apps such as
//     Rogue Amoeba's ARK that no folder scan would ever find), and
//   - apps that only exist as a saved override (e.g. an excluded app that has quit and
//     lives outside the scanned folders), so the user can always undo an override.
//
//  Identity: rows are de-duplicated using the SAME key scheme overrides are stored under
//  (`AppKey`: bundle ID, falling back to the bundle/executable path). Two rows that share
//  any key are the same app.
//

import Foundation

nonisolated struct ManagedApp: Identifiable, Hashable, Sendable {
    let name: String
    let bundleID: String?
    /// The app's bundle path, or -- for a process group with no `.app` bundle -- its
    /// executable path. Doubles as the key fallback and the icon source.
    let path: String?
    let verdict: AudioCapabilityVerdict
    /// True when the app is known to be running regardless of NSWorkspace (it was resolved
    /// from the live Core Audio process list).
    var isRunning: Bool = false

    /// Every key this app's override/volume may be stored under, most specific first.
    var keys: [String] { AppKey.candidates(bundleID: bundleID, path: path) }

    var id: String { keys.first ?? "name:\(name)" }
}

nonisolated enum ManagedAppMerge {

    /// Merges scanned and monitor-resolved apps. Monitor-resolved apps win on conflict
    /// (they describe what is actually running and listed in the popover) and are marked
    /// running. Apps with no key at all can't collide and are kept as they come.
    static func merge(scanned: [ManagedApp], resolved: [ManagedApp]) -> [ManagedApp] {
        var result: [ManagedApp] = []
        var claimedKeys: Set<String> = []

        func add(_ app: ManagedApp) {
            let keys = Set(app.keys)
            if !keys.isEmpty, !keys.isDisjoint(with: claimedKeys) { return }
            claimedKeys.formUnion(keys)
            result.append(app)
        }

        for var app in resolved {
            app.isRunning = true
            add(app)
        }
        scanned.forEach(add)
        return result
    }

    /// Rows for saved overrides that match none of `apps`, so a stale Exclude/Include for
    /// an app that is neither running nor in a scanned folder can still be changed.
    static func orphanEntries(overrides: [String: AppOverride], apps: [ManagedApp]) -> [ManagedApp] {
        let knownKeys = Set(apps.flatMap(\.keys))
        return overrides.keys
            .filter { !knownKeys.contains($0) }
            .sorted()
            .map { key in
                if key.hasPrefix("/") {
                    let name = URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent
                    return ManagedApp(name: name, bundleID: nil, path: key, verdict: .unknown)
                }
                return ManagedApp(name: key, bundleID: key, path: nil, verdict: .unknown)
            }
    }
}
