import Testing

struct AudioCapabilityClassifierTests {

    private func meta(
        bundleID: String? = "com.example.app",
        category: String? = nil,
        mic: Bool = false,
        camera: Bool = false,
        documentTypes: [String] = [],
        frameworks: [String] = [],
        libraries: [String] = [],
        handlesWebURLs: Bool = false,
        shim: Bool = false,
        backgroundOnly: Bool = false,
        agent: Bool = false,
        path: String? = nil
    ) -> AppAudioMetadata {
        AppAudioMetadata(
            bundleID: bundleID,
            category: category,
            declaresMicrophoneUsage: mic,
            declaresCameraUsage: camera,
            documentTypeIdentifiers: documentTypes,
            embeddedFrameworkNames: frameworks,
            linkedLibraryNames: libraries,
            handlesWebURLs: handlesWebURLs,
            isChromiumAppShim: shim,
            isBackgroundOnly: backgroundOnly,
            isAgent: agent,
            bundlePath: path
        )
    }

    @Test func emptyMetadataIsUnknown() {
        #expect(AudioCapabilityClassifier.classify(meta()) == .unknown)
        #expect(AudioCapabilityClassifier.classify(AppAudioMetadata()) == .unknown)
    }

    @Test(arguments: [
        "com.google.Chrome", "com.apple.Safari", "org.mozilla.firefox", "com.brave.Browser",
        "company.thebrowser.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi",
        "com.hnc.Discord", "net.whatsapp.WhatsApp", "com.apple.MobileSMS", "us.zoom.xos",
        "com.microsoft.teams2", "com.tinyspeck.slackmacgap", "ru.keepcoder.Telegram",
        "org.whispersystems.signal-desktop", "com.apple.FaceTime", "com.spotify.client",
        "org.videolan.vlc",
    ])
    func knownBundleIDsAreAudioCapable(bundleID: String) {
        #expect(AudioCapabilityClassifier.classify(meta(bundleID: bundleID)).isAudioCapable)
    }

    @Test func chromiumAppShimsAreAudioCapable() {
        #expect(AudioCapabilityClassifier.classify(
            meta(bundleID: "com.google.Chrome.app.cinhimbnkkaeohfgghhklpknlkffjgod")
        ).isAudioCapable)
        #expect(AudioCapabilityClassifier.classify(meta(bundleID: "com.example.pwa", shim: true)).isAudioCapable)
    }

    @Test func webLinkHandlersAreAudioCapable() {
        #expect(AudioCapabilityClassifier.classify(meta(handlesWebURLs: true)).isAudioCapable)
    }

    @Test(arguments: [
        "public.app-category.social-networking", "public.app-category.music",
        "public.app-category.video", "public.app-category.entertainment",
        "public.app-category.games", "public.app-category.action-games",
    ])
    func strongCategoriesAreAudioCapable(category: String) {
        #expect(AudioCapabilityClassifier.classify(meta(category: category)).isAudioCapable)
    }

    @Test(arguments: [
        "public.app-category.productivity", "public.app-category.developer-tools",
        "public.app-category.utilities", "public.app-category.business",
        "public.app-category.education", "public.app-category.lifestyle",
    ])
    func otherCategoriesAloneAreUnknown(category: String) {
        #expect(AudioCapabilityClassifier.classify(meta(category: category)) == .unknown)
    }

    @Test func plainElectronAppStaysUnknownEvenWithMicAndCameraStrings() {
        // Electron apps routinely ship mic/camera usage strings; they must not qualify
        // on their own (they fall back to "appears after it plays sound").
        let verdict = AudioCapabilityClassifier.classify(
            meta(category: "public.app-category.developer-tools", mic: true, camera: true,
                 frameworks: ["Electron Framework.framework", "Squirrel.framework"])
        )
        #expect(verdict == .unknown)
    }

    @Test func electronAppInSocialCategoryIsAudioCapable() {
        #expect(AudioCapabilityClassifier.classify(
            meta(bundleID: "com.example.chat", category: "public.app-category.social-networking",
                 frameworks: ["Electron Framework.framework"])
        ).isAudioCapable)
    }

    @Test func webRTCFrameworkQualifiesOnItsOwn() {
        #expect(AudioCapabilityClassifier.classify(
            meta(frameworks: ["LiveKitWebRTC.framework"])
        ).isAudioCapable)
    }

    @Test func manyAudioLibrariesQualifyButFewDoNot() {
        let few = meta(libraries: ["CoreAudio", "AudioToolbox", "AVFoundation", "WebKit"])
        #expect(AudioCapabilityClassifier.classify(few) == .unknown)

        let many = meta(libraries: ["CoreAudio", "AudioToolbox", "AudioUnit", "AVFAudio"])
        #expect(AudioCapabilityClassifier.classify(many).isAudioCapable)
    }

    @Test func avFoundationAloneNeverCounts() {
        let verdict = AudioCapabilityClassifier.classify(
            meta(mic: true, camera: true, libraries: ["AVFoundation", "CoreMedia", "VideoToolbox"])
        )
        #expect(verdict == .unknown)
    }

    @Test func mediaDocumentTypesCountUpToCap() {
        let types = ["public.audio", "public.movie", "public.mp3", "public.mpeg-4"]
        #expect(AudioCapabilityClassifier.classify(meta(documentTypes: types)).isAudioCapable)
        #expect(AudioCapabilityClassifier.classify(meta(documentTypes: ["public.audio"])) == .unknown)
        // Unrelated UTIs (an archiver or editor claiming many types) don't count.
        #expect(AudioCapabilityClassifier.classify(
            meta(documentTypes: ["public.plain-text", "public.zip-archive", "public.json", "public.html"])
        ) == .unknown)
    }

    @Test func reasonIsReportedForLogging() {
        let verdict = AudioCapabilityClassifier.classify(meta(bundleID: "com.google.Chrome"))
        #expect(verdict.reason.contains("com.google.Chrome"))
        #expect(AudioCapabilityVerdict.unknown.reason == "no audio signal found")
    }

    // MARK: Background helpers

    private static let arkPath = "/Library/Audio/Plug-Ins/HAL/ARK.driver/Contents/Resources/Audio Routing Kit (ARK).app"

    /// Metadata shaped like Rogue Amoeba's ARK helper: 4 audio libraries + microphone string
    /// would score 5 (>= threshold) if it were not recognised as a background helper.
    private func arkLike(backgroundOnly: Bool = true, path: String? = arkPath) -> AppAudioMetadata {
        meta(bundleID: "com.rogueamoeba.arkaudiod", mic: true,
             libraries: ["CoreAudio", "AudioToolbox", "AudioUnit", "AVFAudio"],
             backgroundOnly: backgroundOnly, path: path)
    }

    @Test func arkLikeHelperIsUnknownWithAnExplanation() {
        let result = AudioCapabilityClassifier.classifyDetailed(arkLike())
        #expect(result.verdict == .unknown)
        #expect(result.note.contains("LSBackgroundOnly"))
    }

    @Test func driverBundlePathAloneBlocksAutoListing() {
        let result = AudioCapabilityClassifier.classifyDetailed(arkLike(backgroundOnly: false))
        #expect(result.verdict == .unknown)
        #expect(result.note.contains("driver/plug-in"))
    }

    @Test func sameSignalsWithoutBackgroundFlagsWouldHavePassed() {
        // Guards the premise: it is the new rules, not the weights, that keep ARK out.
        #expect(AudioCapabilityClassifier.classify(arkLike(backgroundOnly: false, path: "/Applications/Fake.app")).isAudioCapable)
    }

    @Test(arguments: [
        "/Library/Audio/Plug-Ins/Components/Thing.component/Contents/Helper.app",
        "/Library/Audio/Plug-Ins/VST3/Synth.vst3/Contents/Helper.app",
        "/Library/Extensions/Foo.driver/Contents/Resources/Bar.app",
        "/Library/Foo/Thing.plugin/Contents/Bar.app",
    ])
    func pluginAndDriverAncestorsAreDetected(path: String) {
        #expect(AudioCapabilityClassifier.isInsidePluginOrDriver(path: path))
    }

    @Test(arguments: [
        "/Applications/Spotify.app",
        "/Applications/Utilities/Audio MIDI Setup.app",
        "/Users/me/Applications/Chrome Apps.localized/YouTube Music.app",
        "/System/Applications/Music.app",
    ])
    func normalAppPathsAreNotPluginPaths(path: String) {
        #expect(!AudioCapabilityClassifier.isInsidePluginOrDriver(path: path))
    }

    @Test func curatedAppsStillWinOverBackgroundRules() {
        let curated = meta(bundleID: "com.spotify.client", backgroundOnly: true, agent: true, path: Self.arkPath)
        #expect(AudioCapabilityClassifier.classify(curated).isAudioCapable)
    }

    @Test func chromiumShimsStillWinOverBackgroundRules() {
        let shim = meta(bundleID: "com.example.pwa", backgroundOnly: true, path: Self.arkPath)
        #expect(AudioCapabilityClassifier.classify(meta(bundleID: "com.example.pwa", shim: true, backgroundOnly: true, path: Self.arkPath)).isAudioCapable)
        #expect(AudioCapabilityClassifier.classify(shim) == .unknown)
    }

    @Test func normalAppsAreUnaffectedByTheNewRules() {
        let normal = meta(bundleID: "com.example.player", mic: true,
                          libraries: ["CoreAudio", "AudioToolbox", "AudioUnit", "AVFAudio"],
                          path: "/Applications/Player.app")
        #expect(AudioCapabilityClassifier.classify(normal).isAudioCapable)
    }

    @Test func agentIgnoresIncidentalSignals() {
        // Same libraries + mic as `normalAppsAreUnaffectedByTheNewRules`, but an LSUIElement
        // agent: plumbing signals no longer qualify it.
        let agent = meta(bundleID: "com.example.menubar", mic: true,
                         libraries: ["CoreAudio", "AudioToolbox", "AudioUnit", "AVFAudio"],
                         agent: true, path: "/Applications/MenuBarThing.app")
        let result = AudioCapabilityClassifier.classifyDetailed(agent)
        #expect(result.verdict == .unknown)
        #expect(result.note.contains("agent"))
    }

    @Test func agentWithIntentSignalsIsStillListed() {
        // A menu bar music/chat utility is a legitimate audio app: intent signals still count.
        let music = meta(bundleID: "com.example.menubarmusic", category: "public.app-category.music",
                         agent: true, path: "/Applications/MenuBarMusic.app")
        #expect(AudioCapabilityClassifier.classify(music).isAudioCapable)

        let browserLike = meta(bundleID: "com.example.wrapper", handlesWebURLs: true, agent: true)
        #expect(AudioCapabilityClassifier.classify(browserLike).isAudioCapable)
    }

    @Test func plistFlagParsing() {
        #expect(AppAudioMetadataReader.plistFlag(true))
        #expect(AppAudioMetadataReader.plistFlag("1"))
        #expect(AppAudioMetadataReader.plistFlag("YES"))
        #expect(!AppAudioMetadataReader.plistFlag(false))
        #expect(!AppAudioMetadataReader.plistFlag("0"))
        #expect(!AppAudioMetadataReader.plistFlag(nil))
    }
}
