//
//  UpdateService.swift
//  TurtleSonic
//
//  Drives "Check for Updates" in the About window: asks GitHub for the repository's
//  latest release, tells the UI whether there is something newer, and on request
//  downloads and installs it (see `UpdateInstaller`).
//
//  Where it looks: the `TurtleSonicGitHubRepository` key ("owner/name") in
//  `Config/TurtleSonic-Info.plist`. While that is empty the service reports
//  `.notConfigured` and the buttons stay disabled. The repository must be public:
//  the check uses GitHub's unauthenticated API (60 requests/hour per IP), and a
//  private repository answers 404.
//

import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class UpdateService {
    enum State: Equatable {
        case notConfigured
        case idle
        case checking
        case upToDate(version: String)
        case available(UpdateInfo)
        case downloading(version: String)
        case installing(version: String)
        case failed(String)
    }

    private(set) var state: State
    let currentVersion: String
    /// The configured repository's page on github.com, nil when none is configured.
    let repositoryWebURL: URL?

    @ObservationIgnored private let repository: UpdateRepository?
    @ObservationIgnored private let logger = AppLogger(subsystem: "com.TurtleSonic.TurtleSonic", category: "Updates")

    init(infoDictionary: [String: Any]? = Bundle.main.infoDictionary) {
        currentVersion = (infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""
        repository = UpdateRepository((infoDictionary?["TurtleSonicGitHubRepository"] as? String) ?? "")
        repositoryWebURL = repository?.webURL
        state = repository == nil ? .notConfigured : .idle
    }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    var canCheck: Bool {
        if case .notConfigured = state { return false }
        return !isBusy
    }

    // MARK: - Check

    func checkForUpdates() async {
        guard let repository, canCheck else { return }
        state = .checking
        do {
            let release = try await Self.fetchLatestRelease(from: repository, appVersion: currentVersion)
            switch try UpdateChecker.evaluate(release: release, currentVersion: currentVersion) {
            case .upToDate(let current):
                state = .upToDate(version: current.description)
            case .available(let info):
                state = .available(info)
            }
        } catch {
            fail(error)
        }
    }

    @concurrent
    private static func fetchLatestRelease(from repository: UpdateRepository, appVersion: String) async throws -> GitHubRelease {
        var request = URLRequest(url: repository.latestReleaseAPIURL)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("TurtleSonic/\(appVersion)", forHTTPHeaderField: "User-Agent")

        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request, delegate: GitHubRedirectGuard())
        guard let http = response as? HTTPURLResponse else { throw UpdateServiceError.badResponse }
        guard http.statusCode == 200 else { throw UpdateServiceError.http(http.statusCode, repository.slug) }
        return try JSONDecoder().decode(GitHubRelease.self, from: data)
    }

    // MARK: - Install

    /// Downloads and verifies the available update, then quits so it can be swapped in
    /// and the app relaunched. If this copy can't replace itself (a development build, or
    /// a folder without write permission), it shows the verified new app in Finder instead.
    func installUpdate() async {
        guard case .available(let info) = state else { return }
        let version = info.version.description
        state = .downloading(version: version)
        do {
            let staged = try await UpdateInstaller.downloadAndStage(
                info: info,
                expectedBundleID: Bundle.main.bundleIdentifier ?? "",
                runningAppURL: Bundle.main.bundleURL
            )
            if let blocker = UpdateInstaller.replacementBlocker(for: Bundle.main.bundleURL) {
                logger.info("Update \(version) staged but not installed in place: \(blocker)")
                NSWorkspace.shared.activateFileViewerSelecting([staged.appURL])
                state = .failed("TurtleSonic \(version) was downloaded and checked, but this copy can't replace itself because \(blocker). The new version is shown in Finder; drag it into Applications to finish.")
                return
            }
            state = .installing(version: version)
            try UpdateInstaller.launchReplacement(
                staged: staged,
                replacing: Bundle.main.bundleURL,
                processID: ProcessInfo.processInfo.processIdentifier
            )
            logger.info("Installing update \(version); quitting so the new version can replace this one.")
            NSApp.terminate(nil)
        } catch {
            fail(error)
        }
    }

    // MARK: - Errors

    private func fail(_ error: Error) {
        logger.error("Update failed: \(error.localizedDescription)")
        state = .failed(Self.message(for: error))
    }

    static func message(for error: Error) -> String {
        if error is URLError {
            return "Couldn't reach GitHub. Check your internet connection and try again."
        }
        if error is DecodingError {
            return "GitHub's response wasn't in the format TurtleSonic expected."
        }
        return error.localizedDescription
    }
}

nonisolated enum UpdateServiceError: Error, LocalizedError {
    case badResponse
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .badResponse:
            return "GitHub's response wasn't understood."
        case .http(404, let repository):
            return "No release was found for \(repository). The repository must be public and have a published release."
        case .http(403, _), .http(429, _):
            return "GitHub is limiting requests right now. Please try again later."
        case .http(let status, _):
            return "GitHub returned an error (HTTP \(status))."
        }
    }
}
