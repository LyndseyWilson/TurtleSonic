//
//  AppsManagerModel.swift
//  TurtleSonic
//
//  State behind the Include/Exclude window: the installed-app list (scanned off the
//  main actor), which apps are running, the persisted overrides, and the search /
//  filter state. Override edits are written through `AppSettingsStore` and reported to
//  the owner via `onSettingsChanged`, which pushes them into the live monitor.
//

import AppKit
import Observation

@MainActor
@Observable
final class AppsManagerModel {

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case running = "Running"
        case overridden = "Overridden"

        var id: String { rawValue }
    }

    /// Apps found by scanning the installed-apps folders.
    private(set) var installedApps: [ManagedApp] = []
    private(set) var isLoading = false
    private(set) var settings: AppSettings
    private(set) var runningPaths: Set<String> = []
    private(set) var runningBundleIDs: Set<String> = []

    var searchText = ""
    var filter: Filter = .all

    @ObservationIgnored var onSettingsChanged: ((AppSettings) -> Void)?
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private let store: AppSettingsStore
    /// Source of every app group resolved from the Core Audio process list. Its
    /// `resolvedApps` is observable, so the window updates live as apps start audio.
    @ObservationIgnored private let monitor: AudioProcessMonitor

    init(store: AppSettingsStore, monitor: AudioProcessMonitor) {
        self.store = store
        self.monitor = monitor
        settings = store.settings
    }

    /// Everything the window lists: scanned apps merged with every monitor-resolved group
    /// (so anything the popover can show can be excluded here), plus rows for saved
    /// overrides that match no app (so a stale Exclude can always be undone).
    var allApps: [ManagedApp] {
        let merged = ManagedAppMerge.merge(scanned: installedApps, resolved: monitor.resolvedApps)
        return merged + ManagedAppMerge.orphanEntries(overrides: settings.appOverrides, apps: merged)
    }

    // MARK: - Lifecycle

    /// Called each time the window is shown: refreshes the cached app list and starts
    /// tracking launches/quits so the "running" markers stay current.
    func windowDidOpen() {
        settings = store.settings
        refreshRunning()
        reload()

        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refreshRunning() }
                }
            )
        }
    }

    func windowDidClose() {
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
        loadTask?.cancel()
    }

    private func reload() {
        loadTask?.cancel()
        isLoading = true
        let handlerPaths = Self.webHandlerPaths()
        let snapshots = Self.runningSnapshots()
        loadTask = Task { [weak self] in
            let apps = await InstalledAppsScanner.scan(webHandlerPaths: handlerPaths, runningApps: snapshots)
            guard !Task.isCancelled, let self else { return }
            self.installedApps = apps
            self.isLoading = false
        }
    }

    private func refreshRunning() {
        let snapshots = Self.runningSnapshots()
        runningPaths = Set(snapshots.map(\.bundlePath))
        runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    private static func runningSnapshots() -> [RunningAppSnapshot] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, let url = app.bundleURL else { return nil }
            return RunningAppSnapshot(bundlePath: url.resolvingSymlinksInPath().path)
        }
    }

    private static func webHandlerPaths() -> Set<String> {
        guard let probe = URL(string: "https://example.com") else { return [] }
        return Set(NSWorkspace.shared.urlsForApplications(toOpen: probe).map { $0.resolvingSymlinksInPath().path })
    }

    // MARK: - Queries

    func override(for app: ManagedApp) -> AppOverride {
        settings.override(bundleID: app.bundleID, path: app.path)
    }

    func isRunning(_ app: ManagedApp) -> Bool {
        app.isRunning
            || (app.path.map(runningPaths.contains) ?? false)
            || (app.bundleID.map(runningBundleIDs.contains) ?? false)
    }

    var overriddenCount: Int { settings.appOverrides.count }

    /// Apps matching the search text and filter; running apps first, then by name.
    var filteredApps: [ManagedApp] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return allApps
            .filter { app in
                switch filter {
                case .all: true
                case .running: isRunning(app)
                case .overridden: override(for: app) != .auto
                }
            }
            .filter { app in
                query.isEmpty
                    || app.name.localizedCaseInsensitiveContains(query)
                    || (app.bundleID?.localizedCaseInsensitiveContains(query) ?? false)
            }
            .sorted { lhs, rhs in
                let lhsRunning = isRunning(lhs), rhsRunning = isRunning(rhs)
                if lhsRunning != rhsRunning { return lhsRunning }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    // MARK: - Edits

    func setOverride(_ newValue: AppOverride, for app: ManagedApp) {
        store.setOverride(newValue, forKeys: app.keys)
        pushSettings()
    }

    func resetAllToAuto() {
        store.resetAllOverrides()
        pushSettings()
    }

    private func pushSettings() {
        settings = store.settings
        onSettingsChanged?(settings)
    }
}
