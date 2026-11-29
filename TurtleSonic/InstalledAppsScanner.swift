//
//  InstalledAppsScanner.swift
//  TurtleSonic
//
//  Finds the apps installed in the standard folders for the Include/Exclude window (the
//  window additionally merges in every group the process monitor resolved -- see
//  `ManagedAppMerge`), and attaches
//  the audio-capability verdict that explains what "Auto" currently does for each.
//  All file work runs off the main actor (`scan` is `nonisolated async`).
//
//  Sources: /Applications, /System/Applications, the two Utilities folders,
//  ~/Applications and ~/Applications/Chrome Apps.localized (installed Chrome web apps),
//  one folder level below /Applications and ~/Applications (e.g. vendor folders), plus
//  any running regular app that lives elsewhere. Only top-level bundles are listed --
//  helper apps nested inside other bundles are never visited. `LSBackgroundOnly` apps
//  are skipped unless currently running.
//

import Foundation

/// A currently running regular app, captured on the main actor so `scan` itself needs
/// no AppKit access.
nonisolated struct RunningAppSnapshot: Hashable, Sendable {
    let bundlePath: String
}

nonisolated enum InstalledAppsScanner {

    static var searchDirectories: [String] {
        let home = NSHomeDirectory()
        return [
            "/Applications",
            "/System/Applications",
            "/Applications/Utilities",
            "/System/Applications/Utilities",
            home + "/Applications",
            home + "/Applications/Chrome Apps.localized",
        ]
    }

    /// Directories whose non-app subfolders are also searched one level deep.
    private static let nestedSearchRoots: Set<String> = ["/Applications", NSHomeDirectory() + "/Applications"]

    static func scan(
        webHandlerPaths: Set<String>,
        runningApps: [RunningAppSnapshot]
    ) async -> [ManagedApp] {
        let runningPaths = Set(runningApps.map(\.bundlePath))
        var candidatePaths: [String] = []
        let fileManager = FileManager.default

        for directory in searchDirectories {
            guard let names = try? fileManager.contentsOfDirectory(atPath: directory) else { continue }
            for name in names.sorted() {
                let path = directory + "/" + name
                if name.hasSuffix(".app") {
                    candidatePaths.append(path)
                } else if nestedSearchRoots.contains(directory), !name.hasPrefix("."),
                          let nested = try? fileManager.contentsOfDirectory(atPath: path) {
                    candidatePaths.append(contentsOf: nested.sorted().filter { $0.hasSuffix(".app") }.map { path + "/" + $0 })
                }
            }
        }
        candidatePaths.append(contentsOf: runningApps.map(\.bundlePath))

        var seenPaths: Set<String> = []
        var seenBundleIDs: Set<String> = []
        var apps: [ManagedApp] = []

        for rawPath in candidatePaths {
            if Task.isCancelled { break }
            let path = URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().path
            guard seenPaths.insert(path).inserted else { continue }

            let infoURL = URL(fileURLWithPath: path).appendingPathComponent("Contents/Info.plist")
            guard let info = NSDictionary(contentsOf: infoURL) as? [String: Any] else { continue }

            let isBackgroundOnly = (info["LSBackgroundOnly"] as? Bool) == true || (info["LSBackgroundOnly"] as? String) == "1"
            if isBackgroundOnly && !runningPaths.contains(path) { continue }

            let bundleID = info["CFBundleIdentifier"] as? String
            if let bundleID, !seenBundleIDs.insert(bundleID).inserted { continue }

            let name = (info["CFBundleDisplayName"] as? String)
                ?? (info["CFBundleName"] as? String)
                ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent

            let metadata = AppAudioMetadataReader.read(
                bundlePath: path,
                handlesWebURLs: webHandlerPaths.contains(path)
            )
            apps.append(
                ManagedApp(
                    name: name,
                    bundleID: bundleID,
                    path: path,
                    verdict: AudioCapabilityClassifier.classify(metadata)
                )
            )
        }
        return apps
    }
}
