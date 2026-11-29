//
//  AppUpdate.swift
//  TurtleSonic
//
//  The pure logic behind "Check for Updates": comparing versions, reading GitHub's
//  "latest release" JSON, and deciding whether it describes something newer that this
//  app can install. No networking or AppKit here, so all of it is unit tested; the
//  networking and installing live in `UpdateService` / `UpdateInstaller`.
//
//  Release convention (what `.github/workflows/release.yml` publishes): a release tagged
//  `v<version>` carrying a disk image asset named `TurtleSonic-<version>.dmg` that holds
//  `TurtleSonic.app`.
//

import Foundation

// MARK: - Version

/// A dotted numeric version such as "0.6.5" or "v1.2". Missing trailing parts count as
/// zero, so "1.0" == "1.0.0". Anything else ("1.2.3-beta", "latest") is not a version.
nonisolated struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    let components: [Int]

    init?(_ string: String) {
        var text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = text.first, first == "v" || first == "V" { text.removeFirst() }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 9,
                  part.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let number = Int(part) else { return nil }
            numbers.append(number)
        }
        components = numbers
    }

    var description: String { components.map(String.init).joined(separator: ".") }

    static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { compare(lhs, rhs) == 0 }
    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool { compare(lhs, rhs) < 0 }

    private static func compare(_ lhs: AppVersion, _ rhs: AppVersion) -> Int {
        for index in 0..<max(lhs.components.count, rhs.components.count) {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return left < right ? -1 : 1 }
        }
        return 0
    }
}

// MARK: - Repository

/// A GitHub repository as "owner/name". Validated so it can safely be put in a URL.
nonisolated struct UpdateRepository: Equatable, Sendable {
    let owner: String
    let name: String

    init?(_ string: String) {
        let parts = string.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, Self.isValid(parts[0]), Self.isValid(parts[1]) else { return nil }
        owner = String(parts[0])
        name = String(parts[1])
    }

    var slug: String { "\(owner)/\(name)" }

    /// The repository's page on github.com (shown in About as the source code link).
    var webURL: URL { URL(string: "https://github.com/\(owner)/\(name)")! }

    /// `GET` this to get the newest published, non-draft, non-prerelease release.
    var latestReleaseAPIURL: URL {
        URL(string: "https://api.github.com/repos/\(owner)/\(name)/releases/latest")!
    }

    private static func isValid(_ part: Substring) -> Bool {
        guard !part.isEmpty, part.count <= 100, part != ".", part != ".." else { return false }
        return part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
    }
}

// MARK: - GitHub release JSON

/// The fields of GitHub's release object that the updater uses.
nonisolated struct GitHubRelease: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let name: String
        let browserDownloadURL: URL
        let size: Int?

        enum CodingKeys: String, CodingKey {
            case name, size
            case browserDownloadURL = "browser_download_url"
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let draft: Bool
    let prerelease: Bool
    let htmlURL: URL?
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name, body, draft, prerelease, assets
        case htmlURL = "html_url"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tagName = try container.decode(String.self, forKey: .tagName)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        draft = try container.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        prerelease = try container.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        htmlURL = try container.decodeIfPresent(URL.self, forKey: .htmlURL)
        assets = try container.decodeIfPresent([Asset].self, forKey: .assets) ?? []
    }
}

// MARK: - Result

/// Everything needed to download and install a newer release.
nonisolated struct UpdateInfo: Equatable, Sendable {
    let version: AppVersion
    let tag: String
    let notes: String
    let releasePageURL: URL?
    let downloadURL: URL
    let assetName: String
    let expectedSize: Int?
}

nonisolated enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(current: AppVersion)
    case available(UpdateInfo)
}

nonisolated enum UpdateCheckError: Error, Equatable, LocalizedError, Sendable {
    case invalidCurrentVersion(String)
    case unrecognizedReleaseTag(String)
    case noDiskImage(version: String)
    case untrustedDownloadURL

    var errorDescription: String? {
        switch self {
        case .invalidCurrentVersion(let version):
            return "This copy of TurtleSonic has an unrecognized version (\"\(version)\"), so it can't check for updates."
        case .unrecognizedReleaseTag(let tag):
            return "The latest release is tagged \"\(tag)\", which isn't a version number TurtleSonic understands."
        case .noDiskImage(let version):
            return "Version \(version) was found, but its release has no .dmg file to install."
        case .untrustedDownloadURL:
            return "The release's download link doesn't point to GitHub, so TurtleSonic won't use it."
        }
    }
}

nonisolated enum UpdateChecker {
    /// Decides whether `release` is a newer version than `currentVersion` that can be
    /// installed. Never returns "available" for the same or an older version.
    static func evaluate(release: GitHubRelease, currentVersion: String) throws -> UpdateCheckResult {
        guard let current = AppVersion(currentVersion) else {
            throw UpdateCheckError.invalidCurrentVersion(currentVersion)
        }
        // `releases/latest` never returns these, but don't trust that.
        if release.draft || release.prerelease { return .upToDate(current: current) }

        guard let latest = AppVersion(release.tagName) else {
            throw UpdateCheckError.unrecognizedReleaseTag(release.tagName)
        }
        guard latest > current else { return .upToDate(current: current) }

        let diskImages = release.assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
        let preferredName = "TurtleSonic-\(latest).dmg".lowercased()
        guard let asset = diskImages.first(where: { $0.name.lowercased() == preferredName }) ?? diskImages.first else {
            throw UpdateCheckError.noDiskImage(version: latest.description)
        }
        guard isTrustedGitHubURL(asset.browserDownloadURL) else { throw UpdateCheckError.untrustedDownloadURL }

        return .available(UpdateInfo(
            version: latest,
            tag: release.tagName,
            notes: release.body ?? "",
            releasePageURL: release.htmlURL,
            downloadURL: asset.browserDownloadURL,
            assetName: asset.name,
            expectedSize: asset.size
        ))
    }

    /// True for https URLs on GitHub's own hosts (github.com, and githubusercontent.com
    /// where release downloads are served from). Used for the download link and every
    /// redirect it goes through.
    static func isTrustedGitHubURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil,
              url.port == nil || url.port == 443,
              let host = url.host?.lowercased() else { return false }
        return host == "github.com" || host.hasSuffix(".github.com")
            || host == "githubusercontent.com" || host.hasSuffix(".githubusercontent.com")
    }
}
