import Foundation
import Testing

struct AppVersionTests {

    @Test func parsesPlainAndPrefixedVersions() {
        #expect(AppVersion("0.6.5")?.components == [0, 6, 5])
        #expect(AppVersion("v1.2")?.components == [1, 2])
        #expect(AppVersion("V3")?.components == [3])
        #expect(AppVersion("  v2.0.1\n")?.components == [2, 0, 1])
    }

    @Test func rejectsAnythingThatIsNotADottedNumber() {
        for text in ["", "v", "1.", ".1", "1..2", "1.2.3-beta", "latest", "1.x", "1.2.3.4.5", "-1.0", "+1.0", "1 .0", "１.０"] {
            #expect(AppVersion(text) == nil, "\(text) should not parse")
        }
    }

    @Test func comparesNumericallyNotAsText() {
        #expect(AppVersion("0.10.0")! > AppVersion("0.9.0")!)
        #expect(AppVersion("1.0.0")! > AppVersion("0.99.99")!)
        #expect(AppVersion("0.6.5")! < AppVersion("0.6.10")!)
    }

    @Test func missingTrailingPartsCountAsZero() {
        #expect(AppVersion("1.0")! == AppVersion("1.0.0")!)
        #expect(AppVersion("1")! == AppVersion("v1.0.0.0")!)
        #expect(!(AppVersion("1.0")! < AppVersion("1.0.0")!))
        #expect(AppVersion("1.0.1")! > AppVersion("1.0")!)
    }

    @Test func descriptionIsTheCleanVersion() {
        #expect(AppVersion("v0.6.5")!.description == "0.6.5")
    }
}

struct UpdateRepositoryTests {

    @Test func acceptsOwnerSlashName() {
        let repo = UpdateRepository("someone/TurtleSonic")
        #expect(repo?.owner == "someone")
        #expect(repo?.name == "TurtleSonic")
        #expect(repo?.slug == "someone/TurtleSonic")
        #expect(repo?.latestReleaseAPIURL.absoluteString == "https://api.github.com/repos/someone/TurtleSonic/releases/latest")
        #expect(repo?.webURL.absoluteString == "https://github.com/someone/TurtleSonic")
    }

    @Test func theProjectsOwnRepositoryIsAccepted() {
        let repo = UpdateRepository("LyndseyWilson/TurtleSonic")
        #expect(repo?.webURL.absoluteString == "https://github.com/LyndseyWilson/TurtleSonic")
        #expect(repo?.latestReleaseAPIURL.absoluteString == "https://api.github.com/repos/LyndseyWilson/TurtleSonic/releases/latest")
    }

    @Test func allowsDotsDashesAndUnderscores() {
        #expect(UpdateRepository("my-org/my_app.v2") != nil)
    }

    @Test func rejectsMalformedOrUnsafeValues() {
        for text in ["", "justOneWord", "a/b/c", "/name", "owner/", "owner/..", "../name", "own er/name",
                     "owner/na?me", "owner/na#me", "owner/na/me", "https://github.com/a/b", "owner/näme"] {
            #expect(UpdateRepository(text) == nil, "\(text) should be rejected")
        }
    }

    @Test func trimsSurroundingWhitespace() {
        #expect(UpdateRepository("  a/b \n")?.slug == "a/b")
    }
}

struct UpdateCheckerTests {

    private func release(
        tag: String = "v0.7.0",
        draft: Bool = false,
        prerelease: Bool = false,
        assets: String? = nil
    ) throws -> GitHubRelease {
        let defaultAssets = """
        [{"name": "TurtleSonic-0.7.0.dmg",
          "browser_download_url": "https://github.com/someone/TurtleSonic/releases/download/v0.7.0/TurtleSonic-0.7.0.dmg",
          "size": 1234}]
        """
        let json = """
        {"tag_name": "\(tag)", "name": "TurtleSonic 0.7.0", "body": "Notes here",
         "draft": \(draft), "prerelease": \(prerelease),
         "html_url": "https://github.com/someone/TurtleSonic/releases/tag/v0.7.0",
         "assets": \(assets ?? defaultAssets)}
        """
        return try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
    }

    @Test func decodesGitHubReleaseJSON() throws {
        let release = try release()
        #expect(release.tagName == "v0.7.0")
        #expect(release.body == "Notes here")
        #expect(release.assets.first?.name == "TurtleSonic-0.7.0.dmg")
        #expect(release.assets.first?.size == 1234)
        #expect(release.htmlURL?.absoluteString == "https://github.com/someone/TurtleSonic/releases/tag/v0.7.0")
    }

    @Test func decodesWhenOptionalFieldsAreMissing() throws {
        let release = try JSONDecoder().decode(GitHubRelease.self, from: Data(#"{"tag_name": "v1.0"}"#.utf8))
        #expect(release.assets.isEmpty)
        #expect(release.body == nil)
        #expect(!release.draft && !release.prerelease)
    }

    @Test func newerReleaseIsAvailableWithItsDiskImage() throws {
        let result = try UpdateChecker.evaluate(release: release(), currentVersion: "0.6.5")
        guard case .available(let info) = result else { Issue.record("expected available"); return }
        #expect(info.version == AppVersion("0.7.0"))
        #expect(info.tag == "v0.7.0")
        #expect(info.assetName == "TurtleSonic-0.7.0.dmg")
        #expect(info.downloadURL.host == "github.com")
        #expect(info.expectedSize == 1234)
        #expect(info.notes == "Notes here")
    }

    @Test func sameVersionIsUpToDate() throws {
        let result = try UpdateChecker.evaluate(release: release(tag: "v0.6.5"), currentVersion: "0.6.5")
        #expect(result == .upToDate(current: AppVersion("0.6.5")!))
    }

    @Test func olderReleaseIsNeverOffered() throws {
        let result = try UpdateChecker.evaluate(release: release(tag: "v0.5.0"), currentVersion: "0.6.5")
        #expect(result == .upToDate(current: AppVersion("0.6.5")!))
    }

    @Test func tenIsNewerThanNine() throws {
        let result = try UpdateChecker.evaluate(release: release(tag: "v0.6.10"), currentVersion: "0.6.9")
        guard case .available = result else { Issue.record("0.6.10 should beat 0.6.9"); return }
    }

    @Test func draftsAndPrereleasesAreIgnored() throws {
        #expect(try UpdateChecker.evaluate(release: release(draft: true), currentVersion: "0.6.5") == .upToDate(current: AppVersion("0.6.5")!))
        #expect(try UpdateChecker.evaluate(release: release(prerelease: true), currentVersion: "0.6.5") == .upToDate(current: AppVersion("0.6.5")!))
    }

    @Test func prefersTheDiskImageNamedForTheVersion() throws {
        let assets = """
        [{"name": "Other.dmg", "browser_download_url": "https://github.com/a/b/releases/download/v0.7.0/Other.dmg"},
         {"name": "TurtleSonic-0.7.0.dmg", "browser_download_url": "https://github.com/a/b/releases/download/v0.7.0/TurtleSonic-0.7.0.dmg"}]
        """
        let result = try UpdateChecker.evaluate(release: release(assets: assets), currentVersion: "0.6.5")
        guard case .available(let info) = result else { Issue.record("expected available"); return }
        #expect(info.assetName == "TurtleSonic-0.7.0.dmg")
    }

    @Test func fallsBackToAnyDiskImage() throws {
        let assets = """
        [{"name": "notes.txt", "browser_download_url": "https://github.com/a/b/releases/download/v0.7.0/notes.txt"},
         {"name": "Installer.DMG", "browser_download_url": "https://github.com/a/b/releases/download/v0.7.0/Installer.DMG"}]
        """
        let result = try UpdateChecker.evaluate(release: release(assets: assets), currentVersion: "0.6.5")
        guard case .available(let info) = result else { Issue.record("expected available"); return }
        #expect(info.assetName == "Installer.DMG")
    }

    @Test func releaseWithoutDiskImageIsAnError() throws {
        #expect(throws: UpdateCheckError.noDiskImage(version: "0.7.0")) {
            try UpdateChecker.evaluate(release: release(assets: "[]"), currentVersion: "0.6.5")
        }
    }

    @Test func downloadLinkOutsideGitHubIsRefused() throws {
        let assets = #"[{"name": "TurtleSonic-0.7.0.dmg", "browser_download_url": "https://evil.example.com/TurtleSonic-0.7.0.dmg"}]"#
        #expect(throws: UpdateCheckError.untrustedDownloadURL) {
            try UpdateChecker.evaluate(release: release(assets: assets), currentVersion: "0.6.5")
        }
    }

    @Test func unrecognizedTagIsAnError() throws {
        #expect(throws: UpdateCheckError.unrecognizedReleaseTag("nightly")) {
            try UpdateChecker.evaluate(release: release(tag: "nightly"), currentVersion: "0.6.5")
        }
    }

    @Test func unrecognizedCurrentVersionIsAnError() throws {
        #expect(throws: UpdateCheckError.invalidCurrentVersion("")) {
            try UpdateChecker.evaluate(release: release(), currentVersion: "")
        }
    }

    @Test func trustedHostsAreOnlyGitHubOverHTTPS() {
        func trusted(_ text: String) -> Bool { UpdateChecker.isTrustedGitHubURL(URL(string: text)!) }
        #expect(trusted("https://github.com/a/b/releases/download/v1/x.dmg"))
        #expect(trusted("https://api.github.com/repos/a/b"))
        #expect(trusted("https://objects.githubusercontent.com/abc"))
        #expect(trusted("https://release-assets.githubusercontent.com/abc"))
        #expect(!trusted("http://github.com/a/b"))
        #expect(!trusted("https://evilgithub.com/a/b"))
        #expect(!trusted("https://github.com.evil.com/a/b"))
        #expect(!trusted("https://github.com@evil.com/a/b"))
        #expect(!trusted("https://user:pw@github.com/a/b"))
        #expect(!trusted("https://github.com:8443/a/b"))
        #expect(!trusted("file:///etc/passwd"))
    }
}

struct UpdateInstallScriptTests {

    @Test func quotingKeepsAnyPathLiteral() {
        #expect(UpdateInstallScript.shellQuote("/Applications/TurtleSonic.app") == "'/Applications/TurtleSonic.app'")
        #expect(UpdateInstallScript.shellQuote("/My Apps/Turtle's \"App\" $HOME `x`.app")
                == "'/My Apps/Turtle'\\''s \"App\" $HOME `x`.app'")
    }

    // MARK: Running the real script against fake apps in a temp folder

    private struct Sandbox {
        let root: URL
        let target: URL
        let staged: URL
        let work: URL

        init(targetName: String = "Target.app") throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("UpdateScriptTests-\(UUID().uuidString)", isDirectory: true)
            target = root.appendingPathComponent(targetName, isDirectory: true)
            staged = root.appendingPathComponent("work/staged/New.app", isDirectory: true)
            work = root.appendingPathComponent("work", isDirectory: true)
            for app in [target, staged] {
                try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            }
            try "old".write(to: target.appendingPathComponent("marker"), atomically: true, encoding: .utf8)
            try "new".write(to: staged.appendingPathComponent("marker"), atomically: true, encoding: .utf8)
        }

        func marker(of app: URL) -> String? {
            try? String(contentsOf: app.appendingPathComponent("marker"), encoding: .utf8)
        }
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
        func cleanUp() { try? FileManager.default.removeItem(at: root) }
    }

    /// PID of a process that has already exited, so the script doesn't wait.
    private func deadPID() throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run()
        process.waitUntilExit()
        return process.processIdentifier
    }

    private func runScript(_ script: String, in sandbox: Sandbox) throws -> Int32 {
        let url = sandbox.root.appendingPathComponent("install.sh")
        try script.write(to: url, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [url.path]
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    @Test func swapsInTheNewVersionAndCleansUp() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanUp() }
        let script = UpdateInstallScript.make(
            parentPID: try deadPID(), stagedApp: sandbox.staged.path, targetApp: sandbox.target.path,
            workDirectory: sandbox.work.path, openCommand: "/usr/bin/true"
        )
        #expect(try runScript(script, in: sandbox) == 0)
        #expect(sandbox.marker(of: sandbox.target) == "new")
        #expect(!sandbox.exists(URL(fileURLWithPath: sandbox.target.path + ".previous")))
        #expect(!sandbox.exists(sandbox.work))
    }

    @Test func worksWhenThePathHasSpacesAndQuotes() throws {
        let sandbox = try Sandbox(targetName: "Turtle's Sonic $x.app")
        defer { sandbox.cleanUp() }
        let script = UpdateInstallScript.make(
            parentPID: try deadPID(), stagedApp: sandbox.staged.path, targetApp: sandbox.target.path,
            workDirectory: sandbox.work.path, openCommand: "/usr/bin/true"
        )
        #expect(try runScript(script, in: sandbox) == 0)
        #expect(sandbox.marker(of: sandbox.target) == "new")
    }

    @Test func restoresTheOldVersionWhenTheCopyFails() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanUp() }
        try FileManager.default.removeItem(at: sandbox.staged)   // nothing to install
        let script = UpdateInstallScript.make(
            parentPID: try deadPID(), stagedApp: sandbox.staged.path, targetApp: sandbox.target.path,
            workDirectory: sandbox.work.path, openCommand: "/usr/bin/true"
        )
        _ = try runScript(script, in: sandbox)
        #expect(sandbox.marker(of: sandbox.target) == "old")
        #expect(!sandbox.exists(URL(fileURLWithPath: sandbox.target.path + ".previous")))
        #expect(sandbox.exists(sandbox.work))   // kept for inspection
    }

    @Test func relaunchesTheAppAfterwards() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanUp() }
        let log = sandbox.root.appendingPathComponent("opened.txt")
        let opener = sandbox.root.appendingPathComponent("fake-open.sh")
        try "#!/bin/bash\necho \"$1\" > '\(log.path)'\n".write(to: opener, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)
        let script = UpdateInstallScript.make(
            parentPID: try deadPID(), stagedApp: sandbox.staged.path, targetApp: sandbox.target.path,
            workDirectory: sandbox.work.path, openCommand: opener.path
        )
        #expect(try runScript(script, in: sandbox) == 0)
        let opened = (try? String(contentsOf: log, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(opened == sandbox.target.path)
    }

    @Test func leavesEverythingAloneIfTheAppNeverQuits() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanUp() }
        // This test process is alive for the whole run, so the script times out waiting.
        // Shorten the wait by editing the loop count; the logic under test is unchanged.
        var script = UpdateInstallScript.make(
            parentPID: getpid(), stagedApp: sandbox.staged.path, targetApp: sandbox.target.path,
            workDirectory: sandbox.work.path, openCommand: "/usr/bin/true"
        )
        script = script.replacingOccurrences(of: "seq 1 120", with: "seq 1 2")
        #expect(try runScript(script, in: sandbox) == 1)
        #expect(sandbox.marker(of: sandbox.target) == "old")
        #expect(sandbox.exists(sandbox.staged))
    }
}
