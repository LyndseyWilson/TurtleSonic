//
//  AudioProcessMonitor.swift
//  TurtleSonic
//
//  Enumerates the running applications that Core Audio's HAL recognizes as client
//  processes, and tracks — live, via property listeners rather than polling — which
//  of them currently have an active output stream (i.e. are actually producing sound).
//
//  Core Audio properties used (all verified against
//  CoreAudio.framework/Headers/AudioHardware.h):
//   - kAudioHardwarePropertyProcessObjectList (on kAudioObjectSystemObject):
//       array of AudioObjectIDs for every client process connected to the HAL.
//   - kAudioProcessPropertyPID: the pid_t for a given Process AudioObject.
//   - kAudioProcessPropertyIsRunningOutput: UInt32/Bool, true while the process has at
//       least one active *output* stream (i.e. is currently producing sound). This is
//       distinct from kAudioProcessPropertyIsRunning, which is also true for input-only IO.
//
//  Helper-process grouping
//  -----------------------
//  Multi-process apps (Discord, Chrome, Edge, Teams, ...) register several separate
//  Core Audio client PIDs — one per helper process (e.g. "Discord Helper (Renderer)")
//  — in addition to (or instead of) the main app PID. Reading each PID's own bundle ID
//  via kAudioProcessPropertyBundleID doesn't help: it returns the helper's own bundle
//  ID (e.g. "com.hnc.Discord.helper.Renderer"), which has no reliable textual
//  relationship to the parent app's bundle ID ("com.hnc.Discord"), and helper bundles
//  rarely declare their own icon.
//
//  Instead, every PID is grouped by walking its on-disk path (from
//  NSRunningApplication.bundleURL/executableURL, or proc_pidpath as a last resort) up
//  to the first ".app" path component — the outermost containing app bundle. All PIDs
//  that resolve to the same outer bundle path collapse into a single row, whose display
//  name/icon/bundle ID are resolved once from that outer bundle (not from any
//  individual helper's own metadata). PIDs with no ".app" ancestor (bare daemons,
//  standalone extensions) fall back to being their own singleton group, unchanged from
//  the prior per-PID behavior.
//

import AppKit
import AudioToolbox
import Darwin
import Observation
import UniformTypeIdentifiers

/// A running application recognized by Core Audio as a client process capable of sound.
/// One or more Core Audio client PIDs belonging to the same outer app bundle (e.g. a
/// main process plus its helper processes) are grouped into a single row.
struct SoundProducingApp: Identifiable {
    /// The resolved, symlink-normalized outer app bundle path, or a synthetic
    /// `"pid:\(pid)"` key when no containing `.app` bundle could be found for that PID.
    let id: String
    let bundleID: String?
    let displayName: String
    let icon: NSImage
    /// The outer `.app` bundle path, or nil for the `"pid:"` singleton fallback.
    let bundlePath: String?
    /// `bundlePath`, or for a `"pid:"` singleton the member's executable path. This is the
    /// path half of the settings key, so overrides and saved volumes resolve identically
    /// here and in the Include/Exclude window (`ManagedApp.path`).
    let keyPath: String?
    /// The live Core Audio client PIDs currently rolled up into this row.
    var memberPIDs: Set<pid_t>
    var isProducingSound: Bool

    /// Stable key for persisted per-app settings (saved volume), or nil when the app has
    /// neither a bundle ID nor a bundle path (the unstable `"pid:"` singletons).
    var persistenceKey: String? {
        AppKey.make(bundleID: bundleID, path: keyPath)
    }

    /// Every key this app's settings may have been stored under.
    var settingsKeyCandidates: [String] {
        AppKey.candidates(bundleID: bundleID, path: keyPath)
    }
}

extension SoundProducingApp: Equatable {
    static func == (lhs: SoundProducingApp, rhs: SoundProducingApp) -> Bool {
        lhs.id == rhs.id
            && lhs.bundleID == rhs.bundleID
            && lhs.displayName == rhs.displayName
            && lhs.memberPIDs == rhs.memberPIDs
            && lhs.isProducingSound == rhs.isProducingSound
    }
}

/// Observes Core Audio's process registry to maintain a live, sorted list of running
/// apps that are registered with the system as being capable of producing sound.
@MainActor
@Observable
final class AudioProcessMonitor {

    private(set) var apps: [SoundProducingApp] = []

    /// EVERY app group resolved from the Core Audio process list (running by definition),
    /// including groups hidden by an Exclude or by the classifier. The Include/Exclude
    /// window merges these into its list so anything the popover can show -- or has hidden
    /// -- can be managed there, even apps no folder scan would find (e.g. ARK, nested in a
    /// driver bundle). Updated live on every refresh.
    private(set) var resolvedApps: [ManagedApp] = []

    /// Called (on the main actor) every time `apps` is recomputed or edited, so owners
    /// can react without relying on a SwiftUI view being on screen. Not tracked by
    /// `@Observable`.
    @ObservationIgnored var onAppsChanged: (([SoundProducingApp]) -> Void)?

    /// The user's per-app overrides (Auto / Include / Exclude). Replaced via
    /// `applySettings(_:)`, which re-runs the list computation immediately.
    private var settings = AppSettings()

    /// General lifecycle logging: refresh() invocations, process list membership
    /// churn, and error conditions.
    private let logger = AppLogger(subsystem: "com.TurtleSonic.TurtleSonic", category: "AudioProcessMonitor")
    /// Helper-process grouping: which PIDs collapse into which outer-app group, and
    /// when groups appear/disappear from the visible list.
    private let groupingLogger = AppLogger(subsystem: "com.TurtleSonic.TurtleSonic", category: "Grouping")
    /// Per-PID `kAudioProcessPropertyIsRunningOutput` reads, listener add/remove
    /// lifecycle, and the resulting per-group aggregated "producing sound" flag —
    /// the signal to correlate against real playback in Console.app when diagnosing
    /// the sound-dot indicator.
    private let outputLogger = AppLogger(subsystem: "com.TurtleSonic.TurtleSonic", category: "OutputStatus")
    private let systemObjectID = AudioObjectID(kAudioObjectSystemObject)
    private let currentPID = ProcessInfo.processInfo.processIdentifier

    private var processListListenerBlock: AudioObjectPropertyListenerBlock?
    private var runningOutputListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]

    /// Cheap, per-PID identity: which outer-bundle group a PID rolls up into. Path-walk
    /// only — no Bundle/NSWorkspace calls. Pruned each `refresh()` to only PIDs
    /// currently present in the Core Audio process list (bounds memory, and correctly
    /// handles a PID number being reused by an unrelated process after the original
    /// exits).
    private var identityCache: [pid_t: PIDIdentity] = [:]

    /// The more expensive per-group display identity (name/icon/bundle ID), resolved
    /// once per distinct outer app bundle regardless of how many sibling helper PIDs
    /// share it. Pruned each `refresh()` to only groups with at least one live member.
    private var groupIdentityCache: [String: GroupIdentity] = [:]

    /// Sticky fallback: groups (outer-bundle keys) in which any member has been seen with
    /// `kAudioProcessPropertyIsRunningOutput == true` since TurtleSonic launched. A group
    /// stays in the set while it has any live member, so a paused app keeps its row (and
    /// slider). This is what lists apps the classifier can't place up front.
    /// Merely being a Core Audio client is NOT enough: the HAL process list includes
    /// every app that ever connected to coreaudiod (Messages, Teams, Claude, ...),
    /// whether or not it can play anything.
    private var producedSoundGroupKeys: Set<String> = []

    /// Up-front classification per group (see `AudioCapabilityClassifier`), computed once
    /// per distinct outer bundle and pruned to live groups.
    private var classificationByGroupKey: [String: GroupClassification] = [:]

    /// Group keys created by `synthesizeIncludedRunningGroups` during the current refresh
    /// (rebuilt from scratch on every refresh).
    private var synthesizedGroupKeys: Set<String> = []

    /// Paths of apps LaunchServices lists as http/https handlers (browsers and web
    /// wrappers), looked up lazily once per launch.
    @ObservationIgnored private lazy var webHandlerPaths: Set<String> = {
        guard let probe = URL(string: "https://example.com") else { return [] }
        return Set(NSWorkspace.shared.urlsForApplications(toOpen: probe).map {
            $0.resolvingSymlinksInPath().path
        })
    }()

    private var workspaceObservers: [NSObjectProtocol] = []

    /// Last-known `kAudioProcessPropertyIsRunningOutput` state per live PID, used to
    /// cheaply recompute a group's aggregated sound-producing flag (logical OR across
    /// members) without re-querying every sibling from Core Audio.
    private var runningOutputByPID: [pid_t: Bool] = [:]

    private var processListAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyProcessObjectList,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    /// Starts observing the process list. Safe to call multiple times; only the first
    /// call installs listeners.
    func start() {
        guard processListListenerBlock == nil else { return }

        // `AudioObjectAddPropertyListenerBlock` is configured (below) to deliver this
        // block on `DispatchQueue.main`, so by the time it runs we're already
        // synchronously on the main thread. `MainActor.assumeIsolated` enters MainActor
        // isolation for the duration of the call without an extra `Task` hop — avoiding
        // a reordering window where two Core Audio notifications delivered back-to-back
        // on the same serial queue could have their MainActor-isolated handlers
        // interleaved with other pending main-actor work in a different order than
        // Core Audio delivered them.
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.logger.debug("Process object list changed; refreshing")
                self.refresh()
            }
        }
        processListListenerBlock = block

        let status = AudioObjectAddPropertyListenerBlock(systemObjectID, &processListAddress, DispatchQueue.main, block)
        if status != noErr {
            logger.error("Failed to add process object list listener: \(status)")
        } else {
            logger.debug("Added process object list listener")
        }

        // An Include-forced app with no audio process object never changes the HAL
        // process list, so launches/quits are observed through NSWorkspace instead.
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.settings.appOverrides.values.contains(.include) else { return }
                        self.refresh()
                    }
                }
            )
        }

        refresh()
    }

    /// Applies new user overrides and immediately recomputes the visible list, so an
    /// Include/Exclude change shows up without a restart.
    func applySettings(_ newSettings: AppSettings) {
        let overridesChanged = newSettings.appOverrides != settings.appOverrides
        settings = newSettings
        // Before `start()` there is nothing to recompute: the first refresh reads these.
        if overridesChanged, processListListenerBlock != nil {
            refresh()
        }
    }

    /// Stops observing the process list and tears down all per-process listeners.
    func stop() {
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
        if let block = processListListenerBlock {
            AudioObjectRemovePropertyListenerBlock(systemObjectID, &processListAddress, DispatchQueue.main, block)
            processListListenerBlock = nil
            logger.debug("Removed process object list listener")
        }
        removeAllRunningOutputListeners()
    }

    // MARK: - Refresh

    /// Re-reads the full process list. Called on launch and whenever
    /// `kAudioHardwarePropertyProcessObjectList` changes (apps connecting to/
    /// disconnecting from Core Audio).
    private func refresh() {
        let objectIDs: [AudioObjectID]
        do {
            objectIDs = try Self.readProcessObjectList(systemObjectID: systemObjectID)
        } catch {
            logger.error("Failed to read process object list: \(error.localizedDescription)")
            return
        }
        logger.debug("refresh(): read \(objectIDs.count) process object(s) from the HAL")

        // Snapshots for change-diffing, used only for logging below.
        let previousPIDs = Set(identityCache.keys)
        let previousGroupKeys = Set(groupIdentityCache.keys)
        let previousProducingByGroupKey = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0.isProducingSound) })

        var objectIDByPID: [pid_t: AudioObjectID] = [:]
        var currentPIDs: Set<pid_t> = []
        var membersByGroupKey: [String: Set<pid_t>] = [:]
        var groupBundlePathByKey: [String: String?] = [:]
        // Whether *any* member seen so far for a group resolves to a real app, either
        // via its own NSRunningApplication or a path-walked outer ".app" bundle. Tracked
        // per group (not per PID) because a helper PID that lacks its own
        // NSRunningApplication can still ride along under a sibling's resolvable
        // identity — see the file-header note on helper-process grouping.
        var groupHasResolvableMember: [String: Bool] = [:]

        for objectID in objectIDs {
            guard let pid = try? Self.readPID(of: objectID), pid > 0, pid != currentPID else { continue }

            // Read and record the audio signal for every live client PID, regardless of
            // whether it resolves to its own NSRunningApplication. Some multi-process
            // apps (e.g. Spotify) drive real audio output through a helper subprocess
            // that never registers its own NSRunningApplication; gating this read on
            // NSRunningApplication resolution silently drops that helper's "producing
            // sound" signal before it can roll up into the app's group.
            let previousIsProducingSound = runningOutputByPID[pid]
            let isProducingSound = (try? Self.readIsRunningOutput(of: objectID)) ?? false
            if previousIsProducingSound != isProducingSound {
                outputLogger.debug("[refresh] PID \(pid) isRunningOutput \(previousIsProducingSound.map(String.init(describing:)) ?? "nil") -> \(isProducingSound)")
            } else {
                outputLogger.debug("[refresh] PID \(pid) isRunningOutput=\(isProducingSound) (unchanged)")
            }
            runningOutputByPID[pid] = isProducingSound

            // NSRunningApplication resolves only to actual applications (not bare
            // daemons/processes); when present it's both a grouping path source and,
            // on its own, sufficient evidence the group should be shown.
            let runningApp = NSRunningApplication(processIdentifier: pid)

            let identity = resolvePIDIdentity(pid: pid, runningApp: runningApp)
            membersByGroupKey[identity.groupKey, default: []].insert(pid)
            groupBundlePathByKey[identity.groupKey] = identity.groupBundlePath
            groupHasResolvableMember[identity.groupKey] =
                (groupHasResolvableMember[identity.groupKey] ?? false)
                || runningApp != nil
                || identity.groupBundlePath != nil

            objectIDByPID[pid] = objectID
            currentPIDs.insert(pid)
        }

        let addedPIDs = currentPIDs.subtracting(previousPIDs)
        let removedPIDs = previousPIDs.subtracting(currentPIDs)
        if !addedPIDs.isEmpty || !removedPIDs.isEmpty {
            logger.info("refresh(): PIDs added=\(addedPIDs.sorted()) removed=\(removedPIDs.sorted())")
        }

        // Bound the caches to what's currently live so PID reuse and app quits don't
        // leak stale identities forever.
        identityCache = identityCache.filter { currentPIDs.contains($0.key) }
        runningOutputByPID = runningOutputByPID.filter { currentPIDs.contains($0.key) }

        // Include-overridden apps that are running but have no Core Audio process object
        // (so never appear in the HAL list) get a synthetic group built from
        // NSRunningApplication, so they can still show a row and hold a saved volume.
        synthesizeIncludedRunningGroups(
            membersByGroupKey: &membersByGroupKey,
            groupBundlePathByKey: &groupBundlePathByKey,
            groupHasResolvableMember: &groupHasResolvableMember
        )

        // Decide inclusion at the GROUP level. A group must first resolve to a real app
        // (NSRunningApplication or outer .app bundle path) -- bare daemons like
        // callservicesd, universalaccessd never qualify. Then `AppVisibilityPolicy`
        // applies, in order: the user's override (Exclude wins, Include forces), the
        // up-front classifier verdict, and finally the sticky "has produced sound"
        // fallback for apps the classifier can't place.
        let resolvableGroupKeys = Set(
            membersByGroupKey.keys.filter { groupHasResolvableMember[$0] == true }
        )
        var includedGroupKeys: Set<String> = []
        for groupKey in resolvableGroupKeys {
            let members = membersByGroupKey[groupKey] ?? []
            if members.contains(where: { runningOutputByPID[$0] == true }) {
                producedSoundGroupKeys.insert(groupKey)
            }
            let bundlePath = groupBundlePathByKey[groupKey] ?? nil
            let classification = classification(forGroup: groupKey, bundlePath: bundlePath, members: members)
            let decision = AppVisibilityPolicy.decide(
                override: settings.override(bundleID: classification.bundleID, path: classification.keyPath),
                verdict: classification.verdict,
                hasProducedSound: producedSoundGroupKeys.contains(groupKey)
            )
            if decision.isShown {
                includedGroupKeys.insert(groupKey)
                if !groupIdentityCache.keys.contains(groupKey) {
                    groupingLogger.info("Group '\(groupKey)' shown: \(decision.reason)")
                }
            }
        }
        // Forget groups with no live members at all (app quit) so a relaunch starts over.
        producedSoundGroupKeys.formIntersection(membersByGroupKey.keys)
        classificationByGroupKey = classificationByGroupKey.filter { membersByGroupKey.keys.contains($0.key) }

        let addedGroupKeys = includedGroupKeys.subtracting(previousGroupKeys)
        let removedGroupKeys = previousGroupKeys.subtracting(includedGroupKeys)
        if !addedGroupKeys.isEmpty || !removedGroupKeys.isEmpty {
            groupingLogger.info("refresh(): groups added=\(addedGroupKeys.sorted()) removed=\(removedGroupKeys.sorted())")
        }
        groupIdentityCache = groupIdentityCache.filter { includedGroupKeys.contains($0.key) }

        var updatedApps: [SoundProducingApp] = []
        for groupKey in includedGroupKeys {
            guard let members = membersByGroupKey[groupKey] else { continue }
            let groupIdentity = resolveGroupIdentity(
                groupKey: groupKey,
                bundlePath: groupBundlePathByKey[groupKey] ?? nil,
                members: members
            )
            let isProducingSound = members.contains { runningOutputByPID[$0] == true }
            if let previous = previousProducingByGroupKey[groupKey], previous != isProducingSound {
                outputLogger.info("[refresh] Group '\(groupIdentity.displayName)' aggregated isProducingSound \(previous) -> \(isProducingSound) (members=\(members.sorted()))")
            }

            updatedApps.append(
                SoundProducingApp(
                    id: groupKey,
                    // Same ID the override lookup used, so a row's keys never differ
                    // from the keys the Include/Exclude window writes.
                    bundleID: classificationByGroupKey[groupKey]?.bundleID ?? groupIdentity.bundleID,
                    displayName: groupIdentity.displayName,
                    icon: groupIdentity.icon,
                    bundlePath: groupBundlePathByKey[groupKey] ?? nil,
                    keyPath: classificationByGroupKey[groupKey]?.keyPath,
                    memberPIDs: members,
                    isProducingSound: isProducingSound
                )
            )
        }

        // Listen on every resolvable group's processes, including ones not yet shown, so
        // a hidden app that starts playing is noticed (and promoted) immediately.
        var listenedObjectIDs: Set<AudioObjectID> = []
        for groupKey in resolvableGroupKeys {
            for pid in membersByGroupKey[groupKey] ?? [] {
                if let objectID = objectIDByPID[pid] {
                    listenedObjectIDs.insert(objectID)
                }
            }
        }

        syncRunningOutputListeners(for: listenedObjectIDs)

        let newResolvedApps = resolvableGroupKeys.compactMap { groupKey -> ManagedApp? in
            guard let classification = classificationByGroupKey[groupKey] else { return nil }
            return ManagedApp(
                name: classification.displayName,
                bundleID: classification.bundleID,
                path: classification.keyPath,
                verdict: classification.verdict,
                isRunning: true
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if newResolvedApps != resolvedApps {
            resolvedApps = newResolvedApps
        }

        apps = Self.sorted(updatedApps)
        logger.debug("refresh() complete: \(self.apps.count) visible group(s)")
        onAppsChanged?(apps)
    }

    // MARK: - Audio capability

    private struct GroupClassification {
        let bundleID: String?
        let verdict: AudioCapabilityVerdict
        let displayName: String
        /// Bundle path, or the executable path of a bundle-less group (the key fallback).
        let keyPath: String?
    }

    /// Up-front classification of a group from its outer bundle's metadata (Info.plist,
    /// embedded frameworks, the main executable's linked libraries, whether
    /// LaunchServices lists it as a web-link handler). Computed once per group. Groups
    /// with no bundle path (the `"pid:"` singletons) are "unknown" and rely on the sticky
    /// "has produced sound" fallback.
    private func classification(forGroup groupKey: String, bundlePath: String?, members: Set<pid_t>) -> GroupClassification {
        if let cached = classificationByGroupKey[groupKey] { return cached }

        let result: GroupClassification
        if let bundlePath {
            let handlesWebURLs = webHandlerPaths.contains(bundlePath)
            let metadata = AppAudioMetadataReader.read(bundlePath: bundlePath, handlesWebURLs: handlesWebURLs)
            let outcome = AudioCapabilityClassifier.classifyDetailed(metadata)
            groupingLogger.info("Classified '\(groupKey)' (\(metadata.bundleID ?? "no bundle ID")): \(outcome.verdict.isAudioCapable ? "audio-capable" : "unknown") -- \(outcome.note)")
            let bundle = Bundle(path: bundlePath)
            let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
            result = GroupClassification(
                bundleID: metadata.bundleID, verdict: outcome.verdict, displayName: name, keyPath: bundlePath
            )
        } else {
            let runningApp = members.sorted().compactMap { NSRunningApplication(processIdentifier: $0) }.first
            let executablePath = members.sorted().compactMap { Self.executablePath(forPID: $0) }.first
            let name = runningApp?.localizedName
                ?? executablePath.map { URL(fileURLWithPath: $0).lastPathComponent }
                ?? runningApp?.bundleIdentifier
                ?? groupKey
            result = GroupClassification(
                bundleID: runningApp?.bundleIdentifier,
                verdict: .unknown,
                displayName: name,
                keyPath: executablePath
            )
        }
        classificationByGroupKey[groupKey] = result
        return result
    }

    /// For every running app the user set to Include whose group isn't already present
    /// from the HAL process list, adds a group made of the app's own running processes.
    /// Such a group has no audio process objects yet, so its slider has nothing to tap:
    /// `AudioMixerEngine` records the gain and `AppDelegate` retries applying it each
    /// time the list is recomputed, which happens as soon as the app registers with
    /// Core Audio (its process object appears in the HAL list).
    private func synthesizeIncludedRunningGroups(
        membersByGroupKey: inout [String: Set<pid_t>],
        groupBundlePathByKey: inout [String: String?],
        groupHasResolvableMember: inout [String: Bool]
    ) {
        synthesizedGroupKeys.removeAll()
        guard settings.appOverrides.values.contains(.include) else { return }

        for runningApp in NSWorkspace.shared.runningApplications {
            let pid = runningApp.processIdentifier
            guard pid > 0, pid != currentPID,
                  let path = runningApp.bundleURL?.path ?? runningApp.executableURL?.path,
                  let groupPath = Self.outerBundlePath(fromPath: path),
                  membersByGroupKey[groupPath] == nil || synthesizedGroupKeys.contains(groupPath) else { continue }

            // The outer bundle's own ID (a helper's NSRunningApplication reports the
            // helper's ID, not the app's).
            let outerBundleID = Bundle(path: groupPath)?.bundleIdentifier
            guard settings.override(bundleID: outerBundleID, path: groupPath) == .include else { continue }

            membersByGroupKey[groupPath, default: []].insert(pid)
            groupBundlePathByKey[groupPath] = groupPath
            groupHasResolvableMember[groupPath] = true
            identityCache[pid] = (groupKey: groupPath, groupBundlePath: groupPath)
            runningOutputByPID[pid] = runningOutputByPID[pid] ?? false
            synthesizedGroupKeys.insert(groupPath)
        }
    }

    // MARK: - Helper-process grouping

    /// Cheap per-PID identity: which outer-bundle group a PID belongs to, and the path
    /// to that outer bundle (nil when no `.app` ancestor was found, i.e. a singleton).
    private typealias PIDIdentity = (groupKey: String, groupBundlePath: String?)

    /// Cached per-group display identity, resolved once per distinct outer app bundle.
    private struct GroupIdentity {
        let bundleID: String?
        let displayName: String
        let icon: NSImage
    }

    /// Resolves (and caches) which group a PID belongs to by walking its on-disk path
    /// up to the first containing `.app` bundle. `runningApp` is nil for Core Audio
    /// client PIDs that don't register their own `NSRunningApplication` (e.g. some
    /// helper subprocesses); in that case the path falls back straight to
    /// `proc_pidpath`, which still lets a helper living inside an outer `.app` bundle
    /// (e.g. Spotify's audio helper under `/Applications/Spotify.app/...`) group
    /// correctly.
    private func resolvePIDIdentity(pid: pid_t, runningApp: NSRunningApplication?) -> PIDIdentity {
        if let cached = identityCache[pid] {
            return cached
        }

        let path = runningApp?.bundleURL?.path
            ?? runningApp?.executableURL?.path
            ?? Self.executablePath(forPID: pid)

        let identity: PIDIdentity
        if let path, let groupBundlePath = Self.outerBundlePath(fromPath: path) {
            identity = (groupKey: groupBundlePath, groupBundlePath: groupBundlePath)
        } else {
            // No `.app` ancestor found (bare daemon, standalone extension): behave
            // exactly as the pre-grouping code did — this PID is its own group.
            identity = (groupKey: "pid:\(pid)", groupBundlePath: nil)
        }

        groupingLogger.info("PID \(pid) bundleID=\(runningApp?.bundleIdentifier ?? "nil") path=\(path ?? "nil") -> group '\(identity.groupKey)'")

        identityCache[pid] = identity
        return identity
    }

    /// Resolves (and caches) the display identity for a group: name/icon/bundle ID from
    /// the outer bundle itself, or — for the no-bundle-found singleton fallback — from
    /// that one member PID's existing `NSRunningApplication` metadata.
    private func resolveGroupIdentity(groupKey: String, bundlePath: String?, members: Set<pid_t>) -> GroupIdentity {
        if let cached = groupIdentityCache[groupKey] {
            return cached
        }

        let identity: GroupIdentity
        if let bundlePath, let bundle = Bundle(path: bundlePath) {
            let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? bundle.bundleURL.deletingPathExtension().lastPathComponent
            identity = GroupIdentity(
                bundleID: bundle.bundleIdentifier,
                displayName: displayName,
                icon: NSWorkspace.shared.icon(forFile: bundlePath)
            )
        } else if let runningApp = members.compactMap({ NSRunningApplication(processIdentifier: $0) }).first {
            // Search all members rather than assuming `members.first` is the one with an
            // NSRunningApplication: since PIDs are no longer gated on NSRunningApplication
            // resolution before grouping, a group's first-enumerated member (Set order is
            // unspecified) may be a helper with no NSRunningApplication of its own.
            let bundleID = runningApp.bundleIdentifier
            let displayName = runningApp.localizedName
                ?? bundleID
                ?? runningApp.executableURL?.deletingPathExtension().lastPathComponent
                ?? "Unknown (\(runningApp.processIdentifier))"
            identity = GroupIdentity(
                bundleID: bundleID,
                displayName: displayName,
                icon: runningApp.icon ?? NSWorkspace.shared.icon(for: .applicationBundle)
            )
        } else {
            identity = GroupIdentity(
                bundleID: nil,
                displayName: "Unknown",
                icon: NSWorkspace.shared.icon(for: .applicationBundle)
            )
        }

        groupIdentityCache[groupKey] = identity
        return identity
    }

    /// Walks `path`'s components from the root and returns the path through (and
    /// including) the first component whose name ends in ".app" — the outermost
    /// application bundle containing `path`. Returns nil if no component is a `.app`
    /// bundle. The result is fully symlink-resolved, suitable for use as a stable cache
    /// key.
    private static func outerBundlePath(fromPath path: String) -> String? {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let components = resolved.pathComponents
        guard let appIndex = components.firstIndex(where: { $0.hasSuffix(".app") }) else {
            return nil
        }
        return "/" + components[1...appIndex].joined(separator: "/")
    }

    /// `PROC_PIDPATHINFO_MAXSIZE` (`4 * MAXPATHLEN`, i.e. `4 * 1024`) from
    /// `<sys/proc_info.h>`. The macro itself isn't importable into Swift (its expansion
    /// depends on `MAXPATHLEN`, which isn't bridged), so the value is inlined here.
    private static let procPathInfoMaxSize = 4 * 1024

    /// Last-resort process path lookup via libproc, used only when both
    /// `NSRunningApplication.bundleURL` and `.executableURL` are nil.
    private static func executablePath(forPID pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: procPathInfoMaxSize)
        let length = proc_pidpath(pid, &buffer, UInt32(procPathInfoMaxSize))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    // MARK: - Per-process "is producing sound" listeners

    /// Adds/removes per-process `kAudioProcessPropertyIsRunningOutput` listeners so that
    /// starting/stopping playback updates the UI live without re-enumerating the whole
    /// process list.
    private func syncRunningOutputListeners(for objectIDs: Set<AudioObjectID>) {
        let existing = Set(runningOutputListeners.keys)

        let stale = existing.subtracting(objectIDs)
        let new = objectIDs.subtracting(existing)
        if !stale.isEmpty || !new.isEmpty {
            outputLogger.debug("syncRunningOutputListeners: adding=\(new.sorted()) removing=\(stale.sorted())")
        }

        for staleID in stale {
            removeRunningOutputListener(for: staleID)
        }
        for newID in new {
            addRunningOutputListener(for: newID)
        }
    }

    private func addRunningOutputListener(for objectID: AudioObjectID) {
        // See the comment on the process-object-list listener block in `start()`:
        // Core Audio delivers this block on `DispatchQueue.main`, so we're already
        // synchronously on the main thread by the time it runs. Using
        // `MainActor.assumeIsolated` instead of `Task { @MainActor in }` executes the
        // update immediately and synchronously, with no additional actor-hop that
        // could let two back-to-back Core Audio notifications on this same serial
        // queue be processed out of delivery order.
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.updateRunningOutputStatus(for: objectID)
            }
        }

        // The same block is registered for every selector in `observedProcessSelectors`;
        // each notification just triggers a fresh read of IsRunningOutput.
        var registeredAny = false
        for selector in Self.observedProcessSelectors {
            var address = Self.processPropertyAddress(selector)
            let status = AudioObjectAddPropertyListenerBlock(objectID, &address, DispatchQueue.main, block)
            if status == noErr {
                registeredAny = true
            } else {
                logger.error("Failed to add listener (selector \(selector)) for object \(objectID): \(status)")
            }
        }
        guard registeredAny else { return }
        runningOutputListeners[objectID] = block
        outputLogger.debug("Added process IO-state listeners for object \(objectID)")
    }

    private func removeRunningOutputListener(for objectID: AudioObjectID) {
        guard let block = runningOutputListeners.removeValue(forKey: objectID) else { return }
        for selector in Self.observedProcessSelectors {
            var address = Self.processPropertyAddress(selector)
            AudioObjectRemovePropertyListenerBlock(objectID, &address, DispatchQueue.main, block)
        }
        outputLogger.debug("Removed process IO-state listeners for object \(objectID)")
    }

    private func removeAllRunningOutputListeners() {
        for objectID in runningOutputListeners.keys {
            removeRunningOutputListener(for: objectID)
        }
    }

    /// A single member PID's output status changed. Recomputes just that PID's group's
    /// aggregated flag by OR-ing the last-known per-PID states of its current members
    /// (no synchronous re-query of siblings), updates that one row, and re-sorts.
    ///
    /// Note on signal reliability: `kAudioProcessPropertyIsRunningOutput` reflects
    /// whether a process currently has an *active output IO stream registered* with
    /// the HAL — not whether it's contributing audible (non-zero) samples at this
    /// instant, and not on a guaranteed low-latency cadence. Apps differ in when they
    /// open/tear down that stream relative to actual play/pause (e.g. some keep a
    /// stream open across a pause and only close it after an idle timeout; others
    /// open/close a stream per tab or per track). That app-specific behavior — not a
    /// bug in this aggregation — is the most likely source of the dot appearing to lag
    /// or miss real playback; see the `OutputStatus` log category to correlate which
    /// PID's stream opened/closed against real playback.
    private func updateRunningOutputStatus(for objectID: AudioObjectID) {
        guard let pid = try? Self.readPID(of: objectID) else {
            outputLogger.debug("updateRunningOutputStatus: could not read PID for object \(objectID) (likely already invalidated)")
            return
        }
        let previousIsProducingSound = runningOutputByPID[pid]
        let isProducingSound = (try? Self.readIsRunningOutput(of: objectID)) ?? false
        if previousIsProducingSound != isProducingSound {
            outputLogger.debug("[listener] PID \(pid) isRunningOutput \(previousIsProducingSound.map(String.init(describing:)) ?? "nil") -> \(isProducingSound)")
        } else {
            outputLogger.debug("[listener] PID \(pid) isRunningOutput=\(isProducingSound) (unchanged)")
        }
        runningOutputByPID[pid] = isProducingSound

        guard let groupKey = identityCache[pid]?.groupKey else { return }
        if isProducingSound {
            producedSoundGroupKeys.insert(groupKey)
        }
        guard let index = apps.firstIndex(where: { $0.id == groupKey }) else {
            if isProducingSound {
                // A not-yet-listed app just started producing sound: re-run grouping so
                // it is promoted to audio-capable and gets a row.
                outputLogger.debug("[listener] PID \(pid) started output without a visible row; refreshing")
                refresh()
            } else {
                outputLogger.debug("[listener] PID \(pid) has no current visible group row; output change not reflected in UI")
            }
            return
        }

        let aggregated = apps[index].memberPIDs.contains { runningOutputByPID[$0] == true }
        guard apps[index].isProducingSound != aggregated else { return }
        let displayName = apps[index].displayName
        let previousAggregated = apps[index].isProducingSound
        apps[index].isProducingSound = aggregated
        apps = Self.sorted(apps)
        onAppsChanged?(apps)
        outputLogger.info("[listener] Group '\(displayName)' aggregated isProducingSound \(previousAggregated) -> \(aggregated), triggered by PID \(pid)")
    }

    // MARK: - Sorting

    /// Apps currently producing sound float to the top; ties broken alphabetically.
    private static func sorted(_ apps: [SoundProducingApp]) -> [SoundProducingApp] {
        apps.sorted { lhs, rhs in
            if lhs.isProducingSound != rhs.isProducingSound {
                return lhs.isProducingSound
            }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    // MARK: - Low-level Core Audio property reads

    private static let isRunningOutputAddress = processPropertyAddress(kAudioProcessPropertyIsRunningOutput)

    /// Per-process selectors we listen to. IMPORTANT: the HAL does not reliably
    /// deliver change notifications for `kAudioProcessPropertyIsRunningOutput`
    /// itself (confirmed on macOS 15 by Apple Developer Forums thread 770348, where
    /// only `IsRunning` and `Devices` notifications ever arrive) -- reading it
    /// always returns the correct current value, but listening to it alone leaves
    /// the green dot frozen at whatever it was at launch/refresh. So we also
    /// listen to `kAudioProcessPropertyIsRunning` (fires when a process's IO
    /// starts/stops) and `kAudioProcessPropertyDevices`, and on ANY of them
    /// re-read IsRunningOutput. IsRunningOutput is kept in the list in case a
    /// given macOS version does deliver it. Limitation: if a process keeps IO
    /// running while paused (e.g. holds the stream open feeding silence) or has
    /// live input IO that masks its output stopping, no notification is sent.
    private static let observedProcessSelectors: [AudioObjectPropertySelector] = [
        kAudioProcessPropertyIsRunningOutput,
        kAudioProcessPropertyIsRunning,
        kAudioProcessPropertyDevices,
    ]

    private static func processPropertyAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private enum CoreAudioReadError: Error, LocalizedError {
        case osStatus(String, OSStatus)

        var errorDescription: String? {
            switch self {
            case let .osStatus(context, status):
                return "\(context) failed with OSStatus \(status)"
            }
        }
    }

    private static func readProcessObjectList(systemObjectID: AudioObjectID) throws -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(systemObjectID, &address, 0, nil, &dataSize)
        guard status == noErr else {
            throw CoreAudioReadError.osStatus("AudioObjectGetPropertyDataSize(ProcessObjectList)", status)
        }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        guard count > 0 else { return [] }

        var objectIDs = [AudioObjectID](repeating: AudioObjectID(kAudioObjectUnknown), count: count)
        status = AudioObjectGetPropertyData(systemObjectID, &address, 0, nil, &dataSize, &objectIDs)
        guard status == noErr else {
            throw CoreAudioReadError.osStatus("AudioObjectGetPropertyData(ProcessObjectList)", status)
        }

        return objectIDs
    }

    private static func readPID(of objectID: AudioObjectID) throws -> pid_t {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = -1
        var dataSize = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, &pid)
        guard status == noErr else {
            throw CoreAudioReadError.osStatus("AudioObjectGetPropertyData(PID)", status)
        }
        return pid
    }

    private static func readIsRunningOutput(of objectID: AudioObjectID) throws -> Bool {
        var address = isRunningOutputAddress
        var value: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, &value)
        guard status == noErr else {
            throw CoreAudioReadError.osStatus("AudioObjectGetPropertyData(IsRunningOutput)", status)
        }
        return value != 0
    }
}
