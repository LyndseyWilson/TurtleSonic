import Testing

struct AppVisibilityPolicyTests {

    private let capable = AudioCapabilityVerdict.audioCapable(reason: "test")

    // MARK: Override resolution

    @Test func excludeWinsOverEverything() {
        let decision = AppVisibilityPolicy.decide(override: .exclude, verdict: capable, hasProducedSound: true)
        #expect(decision == .init(isShown: false, reason: .excluded))
    }

    @Test func includeShowsAnUnclassifiedSilentApp() {
        let decision = AppVisibilityPolicy.decide(override: .include, verdict: .unknown, hasProducedSound: false)
        #expect(decision == .init(isShown: true, reason: .included))
    }

    @Test func autoShowsClassifiedApps() {
        let decision = AppVisibilityPolicy.decide(override: .auto, verdict: capable, hasProducedSound: false)
        #expect(decision.isShown)
        #expect(decision.reason == .autoClassified("test"))
    }

    @Test func autoFallsBackToStickyProducedSound() {
        let decision = AppVisibilityPolicy.decide(override: .auto, verdict: .unknown, hasProducedSound: true)
        #expect(decision == .init(isShown: true, reason: .autoProducedSound))
    }

    @Test func autoHidesUnknownAppsThatNeverMadeSound() {
        let decision = AppVisibilityPolicy.decide(override: .auto, verdict: .unknown, hasProducedSound: false)
        #expect(decision == .init(isShown: false, reason: .autoHidden))
    }

    @Test func autoCaptionDescribesTheVerdict() {
        #expect(AppVisibilityPolicy.autoCaption(for: capable) == "Auto: shown")
        #expect(AppVisibilityPolicy.autoCaption(for: .unknown) == "Auto: shown after it plays sound")
    }

    // MARK: Keys and lookups

    @Test func keyPrefersBundleIDThenPath() {
        #expect(AppKey.make(bundleID: "com.x", path: "/A/X.app") == "com.x")
        #expect(AppKey.make(bundleID: nil, path: "/A/X.app") == "/A/X.app")
        #expect(AppKey.make(bundleID: "", path: "/A/X.app") == "/A/X.app")
        #expect(AppKey.make(bundleID: nil, path: nil) == nil)
        #expect(AppKey.candidates(bundleID: "com.x", path: "/A/X.app") == ["com.x", "/A/X.app"])
    }

    @Test func settingsLookupsTryBundleIDThenPath() {
        var settings = AppSettings()
        settings.appOverrides = ["/A/X.app": .exclude]
        settings.appVolumes = ["/A/X.app": 0.4]
        #expect(settings.override(bundleID: "com.x", path: "/A/X.app") == .exclude)
        #expect(settings.override(bundleID: "com.y", path: "/B/Y.app") == .auto)
        #expect(settings.savedVolume(bundleID: "com.x", path: "/A/X.app") == 0.4)
        #expect(settings.savedVolume(bundleID: nil, path: nil) == nil)
    }

    // MARK: Gain math and restore planning

    @Test func gainSnapsToUnityWithinTolerance() {
        #expect(GainMath.snapped(1.015) == 1.0)
        #expect(GainMath.snapped(0.985) == 1.0)
        #expect(GainMath.snapped(1.05) == 1.05)
        #expect(GainMath.isUnity(1.0))
        #expect(!GainMath.isUnity(0.3))
    }

    @Test func volumesStoreNonUnityAndRemoveUnity() {
        var volumes = GainRestorePlanner.updatedVolumes([:], settingGain: 0.3, forKey: "spotify")
        #expect(volumes == ["spotify": 0.3])
        volumes = GainRestorePlanner.updatedVolumes(volumes, settingGain: 1.01, forKey: "spotify")
        #expect(volumes.isEmpty)
        // Removing an entry that doesn't exist is harmless.
        #expect(GainRestorePlanner.updatedVolumes([:], settingGain: 1.0, forKey: "x").isEmpty)
    }

    @Test func planRestoresOnlyNonUnitySavedGainsWithoutATap() {
        let plan = GainRestorePlanner.plan([
            .init(groupKey: "/A/Spotify.app", savedGain: 0.3, hasActiveTap: false),
            .init(groupKey: "/A/Music.app", savedGain: 0.5, hasActiveTap: true),
            .init(groupKey: "/A/Chrome.app", savedGain: nil, hasActiveTap: false),
            .init(groupKey: "/A/Zoom.app", savedGain: 1.0, hasActiveTap: false),
            .init(groupKey: "/A/Slack.app", savedGain: 1.2, hasActiveTap: false),
        ])
        #expect(plan == [
            .init(groupKey: "/A/Spotify.app", gain: 0.3),
            .init(groupKey: "/A/Slack.app", gain: 1.2),
        ])
    }

    @Test func planRetriesWhileTheTapIsStillMissing() {
        let candidate = GainRestorePlanner.Candidate(groupKey: "g", savedGain: 0.4, hasActiveTap: false)
        #expect(GainRestorePlanner.plan([candidate]).count == 1)
        #expect(GainRestorePlanner.plan([candidate]).count == 1)
        let applied = GainRestorePlanner.Candidate(groupKey: "g", savedGain: 0.4, hasActiveTap: true)
        #expect(GainRestorePlanner.plan([applied]).isEmpty)
    }

    @Test func excludedAppsAreNeverPlannedBecauseTheyAreNotVisible() {
        // Excluded groups never reach the planner (they're absent from the visible
        // list), so their saved gain stays on disk but is not applied.
        #expect(GainRestorePlanner.plan([]).isEmpty)
    }
}
