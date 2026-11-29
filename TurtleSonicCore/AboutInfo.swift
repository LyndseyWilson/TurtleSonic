//
//  AboutInfo.swift
//  TurtleSonic
//
//  What the About window shows: app name, version, copyright and licence. Built from
//  the app bundle's Info.plist so the version can never drift from `MARKETING_VERSION`,
//  and free of AppKit so the formatting can be unit tested.
//
//  Licence: TurtleSonic is free software under the GNU General Public License,
//  version 3 only (SPDX `GPL-3.0-only`): exactly version 3, not "or any later
//  version". The notice below is the GPL's "How to Apply These Terms" text, worded for
//  version 3 only. The full licence text is the
//  `LICENSE` file at the repository root; an identical copy, `TurtleSonic/LICENSE.txt`,
//  is bundled into the app so the About window can open it offline. Keep the two
//  files identical.
//

import Foundation

nonisolated struct AboutInfo: Equatable, Sendable {
    let name: String
    let version: String
    let copyright: String

    /// "Version 0.6.2". The build number (`CFBundleVersion`) is deliberately not shown.
    var versionLine: String { "Version \(version)" }

    /// Reads `CFBundleDisplayName`/`CFBundleName`, `CFBundleShortVersionString` and
    /// `NSHumanReadableCopyright`, with fallbacks for a bundle that lacks them (such
    /// as a test host).
    init(infoDictionary: [String: Any]?) {
        let info = infoDictionary ?? [:]
        func string(_ key: String) -> String? {
            guard let value = info[key] as? String, !value.isEmpty else { return nil }
            return value
        }
        name = string("CFBundleDisplayName") ?? string("CFBundleName") ?? "TurtleSonic"
        version = string("CFBundleShortVersionString") ?? "Unknown"
        copyright = string("NSHumanReadableCopyright") ?? ""
    }

    static let licenseName = "GNU General Public License, version 3"
    static let licenseSPDXIdentifier = "GPL-3.0-only"
    static let licenseURL = URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!
    /// Name of the bundled copy of the full licence text (`LICENSE.txt`).
    static let bundledLicenseFileName = "LICENSE"
    static let bundledLicenseFileExtension = "txt"

    static let licenseNotice = """
        This program is free software: you can redistribute it and/or modify it under \
        the terms of the GNU General Public License as published by the Free Software \
        Foundation, version 3 of the License.

        This program is distributed in the hope that it will be useful, but WITHOUT \
        ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS \
        FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

        You should have received a copy of the GNU General Public License along with \
        this program. If not, see <https://www.gnu.org/licenses/>.
        """

    static let thirdPartyNotice = "TurtleSonic uses only Apple's system frameworks and includes no third-party code."
}
