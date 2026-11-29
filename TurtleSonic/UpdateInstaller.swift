//
//  UpdateInstaller.swift
//  TurtleSonic
//
//  Downloads a release's disk image, pulls the new app out of it, and checks it before
//  anything is replaced. Nothing here touches the installed app; `launchReplacement`
//  is the only step that does, and it only starts the swap script (see
//  `UpdateInstallScript`) that runs after TurtleSonic quits.
//
//  Everything downloaded is untrusted until it passes these checks, and lives in its own
//  new, empty, owner-only temp folder:
//   1. The download link and every redirect must be https on GitHub's own hosts.
//   2. The file must be the size GitHub reported for the asset.
//   3. The app inside must have this app's bundle identifier and exactly the release's
//      version number.
//   4. It must have a valid, intact code signature (`codesign --verify --deep --strict`).
//   5. If the running app is signed by a developer team (a Developer ID build), the new
//      app must be signed by the same team. Ad-hoc builds have no team identity to
//      compare, so for them checks 1-4 are what protect the update.
//

import Foundation

nonisolated struct StagedUpdate: Sendable {
    /// Folder holding everything for this update; the swap script deletes it when done.
    let workDirectory: URL
    /// The verified new copy of the app, ready to be moved into place.
    let appURL: URL
}

nonisolated enum UpdateInstallerError: Error, LocalizedError {
    case http(Int)
    case sizeMismatch
    case couldNotOpenDiskImage(String)
    case appNotFoundInDiskImage
    case wrongBundleIdentifier
    case wrongVersion(found: String?, expected: String)
    case invalidSignature
    case differentSigner

    var errorDescription: String? {
        switch self {
        case .http(let status):
            return "The download failed (HTTP \(status))."
        case .sizeMismatch:
            return "The downloaded file isn't the size GitHub reported, so it was discarded. Try again."
        case .couldNotOpenDiskImage:
            return "The downloaded disk image couldn't be opened."
        case .appNotFoundInDiskImage:
            return "The downloaded disk image doesn't contain TurtleSonic.app."
        case .wrongBundleIdentifier:
            return "The downloaded app isn't TurtleSonic (its identifier doesn't match), so it wasn't installed."
        case .wrongVersion(let found, let expected):
            return "The downloaded app is version \(found ?? "unknown"), not the \(expected) the release promised, so it wasn't installed."
        case .invalidSignature:
            return "The downloaded app's code signature is invalid, so it wasn't installed."
        case .differentSigner:
            return "The downloaded app was signed by a different developer than this one, so it wasn't installed."
        }
    }
}

/// Only follows redirects that stay on GitHub's hosts over https.
nonisolated final class GitHubRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url, UpdateChecker.isTrustedGitHubURL(url) {
            completionHandler(request)
        } else {
            completionHandler(nil)   // stop; the 3xx response then counts as a failure
        }
    }
}

nonisolated enum UpdateInstaller {

    // MARK: - Download and verify

    /// Downloads the release's disk image and returns the verified new app, staged in a
    /// fresh temp folder. On any failure the folder is removed and the error thrown.
    @concurrent
    static func downloadAndStage(
        info: UpdateInfo,
        expectedBundleID: String,
        runningAppURL: URL
    ) async throws -> StagedUpdate {
        let fileManager = FileManager.default
        let work = fileManager.temporaryDirectory
            .appendingPathComponent("TurtleSonic-update-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        do {
            let dmg = work.appendingPathComponent("update.dmg")
            try await download(info, to: dmg)
            let app = try await stage(dmg: dmg, in: work, info: info,
                                      expectedBundleID: expectedBundleID, runningAppURL: runningAppURL)
            try? fileManager.removeItem(at: dmg)
            return StagedUpdate(workDirectory: work, appURL: app)
        } catch {
            try? fileManager.removeItem(at: work)
            throw error
        }
    }

    private static func download(_ info: UpdateInfo, to destination: URL) async throws {
        var request = URLRequest(url: info.downloadURL)
        request.timeoutInterval = 60
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

        let (temporaryFile, response) = try await session.download(for: request, delegate: GitHubRedirectGuard())
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw UpdateInstallerError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        if let expected = info.expectedSize {
            let size = (try? FileManager.default.attributesOfItem(atPath: temporaryFile.path)[.size] as? Int) ?? nil
            guard size == expected else { throw UpdateInstallerError.sizeMismatch }
        }
        try FileManager.default.moveItem(at: temporaryFile, to: destination)
    }

    /// Mounts `dmg`, copies the app out, unmounts, and verifies the copy. Exposed (not
    /// private) so it can be exercised against a local disk image without a network.
    @concurrent
    static func stage(
        dmg: URL,
        in work: URL,
        info: UpdateInfo,
        expectedBundleID: String,
        runningAppURL: URL
    ) async throws -> URL {
        let fileManager = FileManager.default
        let mountPoint = work.appendingPathComponent("mount", isDirectory: true)
        let stagedFolder = work.appendingPathComponent("staged", isDirectory: true)
        try fileManager.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: stagedFolder, withIntermediateDirectories: true)

        let attach = try await run("/usr/bin/hdiutil",
                                   ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen",
                                    "-mountpoint", mountPoint.path])
        guard attach.status == 0 else { throw UpdateInstallerError.couldNotOpenDiskImage(attach.output) }

        let stagedApp: URL
        do {
            stagedApp = try await copyApp(from: mountPoint, to: stagedFolder)
        } catch {
            await detach(mountPoint)
            throw error
        }
        await detach(mountPoint)

        try await verify(stagedApp, info: info, expectedBundleID: expectedBundleID, runningAppURL: runningAppURL)
        return stagedApp
    }

    private static func copyApp(from mountPoint: URL, to folder: URL) async throws -> URL {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: mountPoint.path)) ?? []
        let apps = entries.filter { $0.hasSuffix(".app") }
        guard let name = apps.first(where: { $0 == "TurtleSonic.app" }) ?? (apps.count == 1 ? apps[0] : nil) else {
            throw UpdateInstallerError.appNotFoundInDiskImage
        }
        let destination = folder.appendingPathComponent("TurtleSonic.app", isDirectory: true)
        // `ditto` keeps extended attributes and symlinks, which a valid signature depends on.
        let copy = try await run("/usr/bin/ditto", [mountPoint.appendingPathComponent(name).path, destination.path])
        guard copy.status == 0 else { throw UpdateInstallerError.appNotFoundInDiskImage }
        return destination
    }

    private static func detach(_ mountPoint: URL) async {
        if let result = try? await run("/usr/bin/hdiutil", ["detach", mountPoint.path]), result.status == 0 { return }
        _ = try? await run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force"])
    }

    private static func verify(
        _ app: URL,
        info: UpdateInfo,
        expectedBundleID: String,
        runningAppURL: URL
    ) async throws {
        guard let bundle = Bundle(url: app), bundle.bundleIdentifier == expectedBundleID else {
            throw UpdateInstallerError.wrongBundleIdentifier
        }
        let foundVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as? String
        guard let foundVersion, AppVersion(foundVersion) == info.version else {
            throw UpdateInstallerError.wrongVersion(found: foundVersion, expected: info.version.description)
        }
        let signature = try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        guard signature.status == 0 else { throw UpdateInstallerError.invalidSignature }

        if let runningTeam = await teamIdentifier(of: runningAppURL) {
            guard await teamIdentifier(of: app) == runningTeam else { throw UpdateInstallerError.differentSigner }
        }
    }

    /// The developer team that signed the app at `url`, or nil for an ad-hoc/unsigned app.
    private static func teamIdentifier(of url: URL) async -> String? {
        guard let result = try? await run("/usr/bin/codesign", ["-dvv", url.path]) else { return nil }
        for line in result.output.split(separator: "\n") where line.hasPrefix("TeamIdentifier=") {
            let value = line.dropFirst("TeamIdentifier=".count).trimmingCharacters(in: .whitespaces)
            return (value.isEmpty || value == "not set") ? nil : value
        }
        return nil
    }

    // MARK: - Replacing the installed app

    /// Why this copy of the app can't replace itself, or nil if it can. The folder it's
    /// in must be writable, and a development build (run from Xcode) is never replaced.
    static func replacementBlocker(for appURL: URL) -> String? {
        let path = appURL.path
        if path.contains("/DerivedData/") || path.contains("/Build/Products/") {
            return "this copy was launched from a development build folder"
        }
        let parent = appURL.deletingLastPathComponent().path
        if !FileManager.default.isWritableFile(atPath: parent) {
            return "you don't have permission to change the folder it's in (\(parent))"
        }
        return nil
    }

    /// Starts the swap script. The caller must then quit the app: the script waits for
    /// `processID` to exit before replacing `appURL`.
    static func launchReplacement(staged: StagedUpdate, replacing appURL: URL, processID: Int32) throws {
        let script = UpdateInstallScript.make(
            parentPID: processID,
            stagedApp: staged.appURL.path,
            targetApp: appURL.path,
            workDirectory: staged.workDirectory.path
        )
        let scriptURL = staged.workDirectory.appendingPathComponent("install.sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()   // keeps running after this app exits
    }

    // MARK: - Running tools

    private static func run(_ executable: String, _ arguments: [String]) async throws -> (status: Int32, output: String) {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                // Read to EOF first so a chatty tool can't fill the pipe and stall.
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: (process.terminationStatus, String(decoding: data, as: UTF8.self)))
            }
        }
    }
}
