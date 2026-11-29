import Testing

struct ManagedAppMergeTests {

    private static let arkPath = "/Library/Audio/Plug-Ins/HAL/ARK.driver/Contents/Resources/Audio Routing Kit (ARK).app"

    private func app(
        _ name: String, id: String? = nil, path: String? = nil, running: Bool = false
    ) -> ManagedApp {
        ManagedApp(name: name, bundleID: id, path: path, verdict: .unknown, isRunning: running)
    }

    @Test func resolvedAppsOutsideScannedFoldersAreListedAndMarkedRunning() {
        let ark = app("Audio Routing Kit (ARK)", id: "com.rogueamoeba.arkaudiod", path: Self.arkPath)
        let merged = ManagedAppMerge.merge(
            scanned: [app("Safari", id: "com.apple.Safari", path: "/Applications/Safari.app")],
            resolved: [ark]
        )
        #expect(merged.count == 2)
        let listedArk = merged.first { $0.bundleID == "com.rogueamoeba.arkaudiod" }
        #expect(listedArk?.isRunning == true)
        #expect(listedArk?.path == Self.arkPath)
    }

    @Test func sameAppFromBothSourcesCollapsesToOneRunningRow() {
        let scanned = app("Spotify", id: "com.spotify.client", path: "/Applications/Spotify.app")
        let resolved = app("Spotify", id: "com.spotify.client", path: "/Applications/Spotify.app")
        let merged = ManagedAppMerge.merge(scanned: [scanned], resolved: [resolved])
        #expect(merged.count == 1)
        #expect(merged[0].isRunning)
    }

    @Test func rowsSharingABundleIDAtDifferentPathsAreOneApp() {
        // The override key is the bundle ID, so two copies share one override: one row.
        let merged = ManagedAppMerge.merge(
            scanned: [app("Edge", id: "com.microsoft.edgemac", path: "/Applications/Microsoft Edge.app")],
            resolved: [app("Edge", id: "com.microsoft.edgemac", path: "/private/clone/Microsoft Edge.app")]
        )
        #expect(merged.count == 1)
        #expect(merged[0].path == "/private/clone/Microsoft Edge.app")
    }

    @Test func rowsWithoutBundleIDMatchByPath() {
        let merged = ManagedAppMerge.merge(
            scanned: [app("Tool", path: "/opt/tool/Tool.app")],
            resolved: [app("Tool", path: "/opt/tool/Tool.app")]
        )
        #expect(merged.count == 1)
        #expect(merged[0].id == "/opt/tool/Tool.app")
    }

    @Test func differentAppsWithoutSharedKeysStaySeparate() {
        let merged = ManagedAppMerge.merge(
            scanned: [app("A", id: "com.a", path: "/A.app")],
            resolved: [app("B", id: "com.b", path: "/B.app")]
        )
        #expect(merged.count == 2)
    }

    @Test func scannedAppsAreNotMarkedRunningByTheMerge() {
        let merged = ManagedAppMerge.merge(scanned: [app("A", id: "com.a", path: "/A.app")], resolved: [])
        #expect(merged[0].isRunning == false)
    }

    // MARK: Orphans

    @Test func overridesMatchingNoAppBecomeRows() {
        let apps = [app("Safari", id: "com.apple.Safari", path: "/Applications/Safari.app")]
        let orphans = ManagedAppMerge.orphanEntries(
            overrides: ["com.apple.Safari": .include, "com.gone.app": .exclude, Self.arkPath: .exclude],
            apps: apps
        )
        #expect(orphans.map(\.id).sorted() == [Self.arkPath, "com.gone.app"].sorted())
        #expect(orphans.first { $0.path == Self.arkPath }?.name == "Audio Routing Kit (ARK)")
        #expect(orphans.first { $0.bundleID == "com.gone.app" }?.name == "com.gone.app")
    }

    @Test func overridesMatchedByEitherKeyAreNotOrphans() {
        let apps = [app("ARK", id: "com.rogueamoeba.arkaudiod", path: Self.arkPath)]
        #expect(ManagedAppMerge.orphanEntries(overrides: [Self.arkPath: .exclude], apps: apps).isEmpty)
    }

    // MARK: Key consistency between window and popover

    @Test func excludeSetInTheWindowIsSeenByThePopoverLookup() {
        // The window writes under ManagedApp.keys; the popover reads override(bundleID:path:)
        // with the group's bundle ID and key path. For nested ARK they must agree.
        let ark = app("Audio Routing Kit (ARK)", id: "com.rogueamoeba.arkaudiod", path: Self.arkPath, running: true)
        var settings = AppSettings()
        settings.applyOverride(.exclude, forKeys: ark.keys)
        #expect(settings.appOverrides == ["com.rogueamoeba.arkaudiod": .exclude])
        #expect(settings.override(bundleID: "com.rogueamoeba.arkaudiod", path: Self.arkPath) == .exclude)

        let decision = AppVisibilityPolicy.decide(
            override: settings.override(bundleID: ark.bundleID, path: ark.path),
            verdict: .unknown,
            hasProducedSound: true
        )
        #expect(decision.isShown == false)
    }

    @Test func bundleLessGroupsUseTheExecutablePathAsOneConsistentKey() {
        let tool = app("helperd", path: "/usr/libexec/helperd", running: true)
        var settings = AppSettings()
        settings.applyOverride(.exclude, forKeys: tool.keys)
        #expect(settings.appOverrides == ["/usr/libexec/helperd": .exclude])
        #expect(settings.override(bundleID: nil, path: "/usr/libexec/helperd") == .exclude)
    }

    @Test func changingBackToAutoClearsEveryKeyVariant() {
        var settings = AppSettings()
        settings.appOverrides = ["com.x": .exclude, "/A/X.app": .include]
        settings.applyOverride(.auto, forKeys: ["com.x", "/A/X.app"])
        #expect(settings.appOverrides.isEmpty)
    }

    @Test func appWithNoKeysCannotBeOverridden() {
        var settings = AppSettings()
        settings.applyOverride(.exclude, forKeys: app("Mystery").keys)
        #expect(settings.appOverrides.isEmpty)
    }
}
