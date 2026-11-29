//
//  AppAudioMetadata.swift
//  TurtleSonic
//
//  The facts about an app bundle that the audio-capability classifier looks at,
//  plus the (file-reading) code that gathers them. Keeping the gathering separate
//  from `AudioCapabilityClassifier` lets the classifier be a pure function that
//  tests can drive with hand-built metadata.
//

import Foundation

nonisolated struct AppAudioMetadata: Equatable, Sendable {
    var bundleID: String?
    /// `LSApplicationCategoryType`, e.g. "public.app-category.music".
    var category: String?
    var declaresMicrophoneUsage = false
    var declaresCameraUsage = false
    /// Every UTI listed in `CFBundleDocumentTypes` -> `LSItemContentTypes`.
    var documentTypeIdentifiers: [String] = []
    /// File names inside `Contents/Frameworks` (e.g. "Electron Framework.framework").
    var embeddedFrameworkNames: [String] = []
    /// Short names of libraries the main executable links ("AVKit", "CoreAudio", ...).
    var linkedLibraryNames: [String] = []
    /// True if LaunchServices lists the app as a handler for http/https URLs.
    var handlesWebURLs = false
    /// True for Chrome/Edge/Brave... "app shims" (installed web apps / PWAs), which
    /// carry a `CrAppModeShortcutID` Info.plist key.
    var isChromiumAppShim = false
    /// `LSBackgroundOnly`: a faceless background helper, never a user-facing app.
    var isBackgroundOnly = false
    /// `LSUIElement`: an agent (menu bar utility or helper) with no Dock icon.
    var isAgent = false
    /// The bundle's location, used to recognise driver/plug-in-internal helpers.
    var bundlePath: String?
}

nonisolated enum AppAudioMetadataReader {

    /// Reads metadata from the bundle at `bundlePath`. File access only (Info.plist,
    /// the Frameworks directory listing, the first few KB of the main executable);
    /// safe to call off the main actor.
    static func read(bundlePath: String, handlesWebURLs: Bool) -> AppAudioMetadata {
        var metadata = AppAudioMetadata()
        metadata.handlesWebURLs = handlesWebURLs
        metadata.bundlePath = bundlePath

        let bundleURL = URL(fileURLWithPath: bundlePath, isDirectory: true)
        let infoURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        let info = (NSDictionary(contentsOf: infoURL) as? [String: Any]) ?? [:]

        metadata.bundleID = info["CFBundleIdentifier"] as? String
        metadata.category = info["LSApplicationCategoryType"] as? String
        metadata.declaresMicrophoneUsage = info["NSMicrophoneUsageDescription"] != nil
        metadata.declaresCameraUsage = info["NSCameraUsageDescription"] != nil
        metadata.isChromiumAppShim = info["CrAppModeShortcutID"] != nil
        metadata.isBackgroundOnly = plistFlag(info["LSBackgroundOnly"])
        metadata.isAgent = plistFlag(info["LSUIElement"])

        if let documentTypes = info["CFBundleDocumentTypes"] as? [[String: Any]] {
            metadata.documentTypeIdentifiers = documentTypes.flatMap {
                ($0["LSItemContentTypes"] as? [String]) ?? []
            }
        }

        let frameworksURL = bundleURL.appendingPathComponent("Contents/Frameworks")
        metadata.embeddedFrameworkNames =
            (try? FileManager.default.contentsOfDirectory(atPath: frameworksURL.path)) ?? []

        if let executableName = info["CFBundleExecutable"] as? String {
            let executablePath = bundleURL.appendingPathComponent("Contents/MacOS/\(executableName)").path
            metadata.linkedLibraryNames = MachOLinkedLibraries.linkedLibraries(atPath: executablePath)
                .map(Self.shortName(ofInstallName:))
        }
        return metadata
    }

    /// Info.plist booleans are written as `<true/>` or, in older bundles, "1"/"YES".
    static func plistFlag(_ value: Any?) -> Bool {
        switch value {
        case let flag as Bool: return flag
        case let text as String: return ["1", "yes", "true"].contains(text.lowercased())
        case let number as NSNumber: return number.boolValue
        default: return false
        }
    }

    /// "/System/Library/Frameworks/AVKit.framework/Versions/A/AVKit" -> "AVKit".
    static func shortName(ofInstallName installName: String) -> String {
        (installName as NSString).lastPathComponent
    }
}
