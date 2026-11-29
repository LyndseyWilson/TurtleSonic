//
//  AudioCapabilityClassifier.swift
//  TurtleSonic
//
//  Decides, from an app bundle's static metadata, whether an app is audio-capable
//  *up front* -- i.e. should be listed before it has ever produced a sound.
//
//  The classifier only ever says "yes" or "unknown". It never says "no": absence of
//  evidence must not hide an app, because `AudioProcessMonitor` falls back to a sticky
//  "appears once it has actually produced output, and stays while running" rule for
//  every app the classifier can't place. That fallback is the safety net; this type
//  just adds more ways to recognise audio apps early.
//
//  Layered rules (ordered, first match wins) then an additive score:
//   1. Known bundle ID (browsers, messaging/call apps, media players) -> yes.
//   2. Chromium "app shim" (installed web app / PWA; `CrAppModeShortcutID`) -> yes.
//   3. Background helpers are never auto-listed (-> unknown, so they still appear via the
//      sticky fallback or a manual Include): `LSBackgroundOnly` bundles, and bundles that
//      live inside a driver/plug-in (`/Library/Audio/Plug-Ins/...` or any ancestor named
//      *.driver, *.component, *.plugin, ...). Such helpers link audio frameworks and ask
//      for the microphone as plumbing (e.g. Rogue Amoeba's ARK) and would otherwise pass
//      the score. Rules 1-2 still win over this, so curated apps are never blocked.
//   4. Score: sum of the weights below; yes when >= `threshold`.
//      `LSUIElement` agents (menu bar utilities) are NOT hard-blocked -- a menu bar music
//      or chat app is a legitimate audio app, and the user prefers showing over hiding when
//      unsure. Instead their *incidental* signals (linked libraries, mic/camera strings,
//      embedded web engine) are ignored, since agents link audio frameworks for plumbing;
//      their *intent* signals (category, http handling, WebRTC, media document types,
//      curated ID) still count.
//
//      signal                                              weight
//      handles http/https URLs (a browser / web wrapper)     5
//      strong category (social, music, video, ent., games)   5
//      embeds a WebRTC framework (real-time calls)           4
//      media document types (audio/movie UTIs), each         1 (max 4)
//      distinct audio library linked by the main exe         1 (max 4)
//      embeds Electron/CEF (a web engine)                    1
//      declares microphone usage                             1
//      declares camera usage                                 1
//      weak category (education, lifestyle, news, ...)       1
//
//  Weights were chosen by probing every app installed on the dev machine (see the
//  0.1.0 notes): microphone/camera strings and a bundled Electron are near-universal
//  (Xcode, GitHub Desktop, Trello, Notes all declare them) so they are too weak to
//  qualify on their own, while an app that links 4 audio frameworks (CoreAudio,
//  AudioToolbox, AVFAudio, ...) or declares audio/video document types almost always
//  plays sound. A plain Electron app (a note-taker, a code editor) scores 1-3 and
//  stays "unknown"; Electron plus a social/video category or a real-time-call
//  framework passes. Threshold: 4.
//

import Foundation

nonisolated enum AudioCapabilityVerdict: Hashable, Sendable {
    case audioCapable(reason: String)
    case unknown

    var isAudioCapable: Bool {
        if case .audioCapable = self { return true }
        return false
    }

    var reason: String {
        switch self {
        case let .audioCapable(reason): return reason
        case .unknown: return "no audio signal found"
        }
    }
}

/// A verdict plus a human-readable note explaining it (for logging), including *why*
/// an app was left "unknown".
nonisolated struct AudioCapabilityResult: Equatable, Sendable {
    let verdict: AudioCapabilityVerdict
    let note: String
}

nonisolated enum AudioCapabilityClassifier {

    static let threshold = 4

    static func classify(_ metadata: AppAudioMetadata) -> AudioCapabilityVerdict {
        classifyDetailed(metadata).verdict
    }

    static func classifyDetailed(_ metadata: AppAudioMetadata) -> AudioCapabilityResult {
        func yes(_ reason: String) -> AudioCapabilityResult {
            AudioCapabilityResult(verdict: .audioCapable(reason: reason), note: reason)
        }

        if let bundleID = metadata.bundleID {
            if knownBundleIDs.contains(bundleID) {
                return yes("known audio app (\(bundleID))")
            }
            if let prefix = chromiumShimBundleIDPrefixes.first(where: { bundleID.hasPrefix($0) }) {
                return yes("Chromium web app (\(prefix)*)")
            }
        }
        if metadata.isChromiumAppShim {
            return yes("Chromium web app (CrAppModeShortcutID)")
        }

        if metadata.isBackgroundOnly {
            return AudioCapabilityResult(verdict: .unknown, note: "background helper (LSBackgroundOnly); not auto-listed")
        }
        if let path = metadata.bundlePath, isInsidePluginOrDriver(path: path) {
            return AudioCapabilityResult(verdict: .unknown, note: "inside a driver/plug-in bundle; not auto-listed")
        }

        // Agents: ignore incidental signals (see header).
        let incidentalWeight = metadata.isAgent ? 0 : 1

        var score = 0
        var signals: [String] = []
        func add(_ points: Int, _ description: String) {
            guard points > 0 else { return }
            score += points
            signals.append("\(description) +\(points)")
        }

        if metadata.handlesWebURLs {
            add(5, "handles http(s) links")
        }

        if let category = metadata.category {
            if isStrongCategory(category) {
                add(5, "category \(category.replacingOccurrences(of: "public.app-category.", with: ""))")
            } else if weakCategories.contains(category) {
                add(1, "weak category \(category.replacingOccurrences(of: "public.app-category.", with: ""))")
            }
        }

        if metadata.embeddedFrameworkNames.contains(where: { name in
            webRTCFrameworkMarkers.contains { name.localizedCaseInsensitiveContains($0) }
        }) {
            add(4, "embeds WebRTC")
        }
        if metadata.embeddedFrameworkNames.contains(where: { name in
            webEngineFrameworkMarkers.contains { name.hasPrefix($0) }
        }) {
            add(incidentalWeight, "embeds web engine")
        }

        let mediaTypes = Set(metadata.documentTypeIdentifiers).intersection(mediaDocumentTypes).count
        add(min(mediaTypes, 4), "\(mediaTypes) media document type(s)")

        let audioLibraries = Set(metadata.linkedLibraryNames).intersection(audioLibraryNames).count
        add(min(audioLibraries, 4) * incidentalWeight, "\(audioLibraries) audio librar\(audioLibraries == 1 ? "y" : "ies")")

        if metadata.declaresMicrophoneUsage { add(incidentalWeight, "microphone usage") }
        if metadata.declaresCameraUsage { add(incidentalWeight, "camera usage") }

        let agentNote = metadata.isAgent ? " [agent: incidental signals ignored]" : ""
        if score >= threshold {
            return yes("score \(score): " + signals.joined(separator: ", ") + agentNote)
        }
        return AudioCapabilityResult(
            verdict: .unknown,
            note: "no audio signal found (score \(score) < \(threshold))" + agentNote
        )
    }

    /// True if `path` is inside a driver/plug-in-style bundle: under
    /// `/Library/Audio/Plug-Ins`, or with an ancestor directory (above the app bundle
    /// itself) whose extension marks a driver, audio component or plug-in.
    static func isInsidePluginOrDriver(path: String) -> Bool {
        if path.hasPrefix("/Library/Audio/Plug-Ins/") { return true }
        let components = URL(fileURLWithPath: path).pathComponents
        return components.dropLast().contains { component in
            let ext = (component as NSString).pathExtension.lowercased()
            return pluginBundleExtensions.contains(ext)
        }
    }

    private static let pluginBundleExtensions: Set<String> = [
        "driver", "component", "plugin", "kext", "vst", "vst3", "aaxplugin", "appex", "prefpane",
    ]

    // MARK: - Signal tables

    /// Strong App Store categories: apps whose purpose involves sound or media, or
    /// that are people-to-people (calls/voice chat). Includes all game subcategories
    /// (`public.app-category.action-games`, ...).
    private static let strongExactCategories: Set<String> = [
        "public.app-category.social-networking",
        "public.app-category.music",
        "public.app-category.video",
        "public.app-category.entertainment",
        "public.app-category.games",
    ]

    private static func isStrongCategory(_ category: String) -> Bool {
        strongExactCategories.contains(category)
            || (category.hasPrefix("public.app-category.") && category.hasSuffix("-games"))
    }

    private static let weakCategories: Set<String> = [
        "public.app-category.education",
        "public.app-category.lifestyle",
        "public.app-category.news",
        "public.app-category.sports",
        "public.app-category.healthcare-fitness",
    ]

    private static let webRTCFrameworkMarkers = ["WebRTC"]
    private static let webEngineFrameworkMarkers = ["Electron Framework", "Chromium Embedded Framework"]

    private static let mediaDocumentTypes: Set<String> = [
        "public.audio", "public.movie", "public.audiovisual-content", "public.video",
        "public.mp3", "public.mpeg-4", "public.mpeg-4-audio", "com.apple.m4a-audio",
        "com.apple.quicktime-movie", "public.aiff-audio", "com.microsoft.waveform-audio",
    ]

    /// Short names of libraries whose presence in the main executable indicates audio
    /// work. `AVFoundation` is deliberately absent: it also covers camera, image and
    /// document handling, and half the system's apps link it.
    private static let audioLibraryNames: Set<String> = [
        "CoreAudio", "AudioToolbox", "AudioUnit", "AVFAudio", "CoreAudioKit",
        "MediaPlayer", "AVKit", "MediaToolbox", "CoreMIDI",
    ]

    private static let chromiumShimBundleIDPrefixes = [
        "com.google.Chrome.app.", "com.google.Chrome.canary.app.", "com.microsoft.edgemac.app.",
        "com.brave.Browser.app.", "org.chromium.Chromium.app.", "com.vivaldi.Vivaldi.app.",
        "com.operasoftware.Opera.app.", "company.thebrowser.Browser.app.",
    ]

    /// Bundle IDs that are audio apps no matter what their Info.plist says. Browsers are
    /// listed here in addition to the dynamic http-handler check because some register
    /// no URL scheme handlers until set as default.
    static let knownBundleIDs: Set<String> = browserBundleIDs
        .union(messagingAndCallBundleIDs)
        .union(mediaPlayerBundleIDs)

    static let browserBundleIDs: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "org.chromium.Chromium",
        "com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev", "com.microsoft.edgemac.Canary",
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
        "com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly",
        "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.operasoftware.Opera", "com.operasoftware.OperaGX", "com.operasoftware.OperaNeon",
        "com.vivaldi.Vivaldi", "com.kagi.kagimacOS", "org.torproject.torbrowser",
        "com.duckduckgo.macos.browser", "ru.yandex.desktop.yandex-browser",
        "app.zen-browser.zen", "io.gitlab.librewolf-community", "org.waterfoxproject.waterfox",
        "com.sigmaos.sigmaos.macos", "com.pushplaylabs.sidekick", "com.naver.Whale",
        "ai.perplexity.comet", "com.openai.atlas",
    ]

    static let messagingAndCallBundleIDs: Set<String> = [
        "com.apple.MobileSMS", "com.apple.FaceTime", "com.apple.iChat",
        "net.whatsapp.WhatsApp", "WhatsApp",
        "ru.keepcoder.Telegram", "org.telegram.desktop", "com.tdesktop.Telegram",
        "org.whispersystems.signal-desktop",
        "com.hnc.Discord", "com.hnc.DiscordPTB", "com.hnc.DiscordCanary",
        "com.tinyspeck.slackmacgap",
        "com.microsoft.teams", "com.microsoft.teams2",
        "us.zoom.xos", "com.skype.skype", "com.microsoft.skype",
        "com.cisco.webexmeetingsapp", "Cisco-Systems.Spark", "com.webex.meetingmanager",
        "com.facebook.archon", "com.facebook.Messenger", "com.facebook.archon.developerID",
        "com.tencent.xinWeChat", "jp.naver.line.mac", "com.viber.osx",
        "com.logmein.GoToMeeting", "com.bluejeansnet.BlueJeans", "com.google.meet",
        "im.riot.app", "io.element.desktop", "com.mattermost.desktop",
        "com.loom.desktop", "com.teamspeak.TeamSpeak3", "com.teamspeak.client",
        "com.electron.guilded", "com.around.Around", "com.pop.pop", "com.mumble.mumble",
    ]

    static let mediaPlayerBundleIDs: Set<String> = [
        "com.spotify.client", "com.apple.Music", "com.apple.iTunes", "com.apple.TV",
        "com.apple.podcasts", "com.apple.Podcasts", "com.apple.QuickTimePlayerX",
        "com.apple.garageband10", "com.apple.logic10", "com.apple.VoiceMemos",
        "org.videolan.vlc", "io.mpv", "com.colliderli.iina", "org.xbmc.kodi",
        "tv.plex.desktop", "com.plexapp.plexmediaserver", "com.tidal.desktop",
        "com.deezer.deezer-desktop", "com.amazon.music", "com.soundcloud.desktop",
        "com.sonos.macController2", "com.sonos.macController", "fm.last.Last.fm",
        "com.netease.163music", "com.tencent.QQMusicMac", "com.apple.Photos",
        "com.audacityteam.audacity", "org.audacityteam.audacity",
        "com.obsproject.obs-studio", "com.apple.FinalCut", "com.apple.iMovieApp",
        "com.twitch.desktop", "tv.twitch.desktop",
    ]
}
