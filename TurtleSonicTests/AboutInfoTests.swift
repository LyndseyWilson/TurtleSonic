import Testing

struct AboutInfoTests {

    @Test func readsFieldsFromInfoDictionary() {
        let info = AboutInfo(infoDictionary: [
            "CFBundleName": "TurtleSonic",
            "CFBundleShortVersionString": "0.6.0",
            "CFBundleVersion": "7",
            "NSHumanReadableCopyright": "Copyright © 2026 Someone",
        ])
        #expect(info.name == "TurtleSonic")
        #expect(info.version == "0.6.0")
        #expect(info.copyright == "Copyright © 2026 Someone")
        // The build number ("7") is not part of the version line.
        #expect(info.versionLine == "Version 0.6.0")
    }

    @Test func displayNameWinsOverBundleName() {
        let info = AboutInfo(infoDictionary: ["CFBundleDisplayName": "Display", "CFBundleName": "Bundle"])
        #expect(info.name == "Display")
    }

    @Test func emptyStringsAreTreatedAsMissing() {
        let info = AboutInfo(infoDictionary: ["CFBundleName": "", "CFBundleShortVersionString": ""])
        #expect(info.name == "TurtleSonic")
        #expect(info.version == "Unknown")
    }

    @Test func missingDictionaryFallsBackToDefaults() {
        let info = AboutInfo(infoDictionary: nil)
        #expect(info.name == "TurtleSonic")
        #expect(info.versionLine == "Version Unknown")
        #expect(info.copyright.isEmpty)
    }

    @Test func licenseIsExactlyGPLVersion3WithNoLaterVersionClause() {
        #expect(AboutInfo.licenseNotice.contains("Free Software Foundation, version 3 of the License."))
        #expect(AboutInfo.licenseNotice.contains("WITHOUT ANY WARRANTY"))
        #expect(AboutInfo.licenseSPDXIdentifier == "GPL-3.0-only")
        for text in [AboutInfo.licenseNotice, AboutInfo.licenseName, AboutInfo.licenseSPDXIdentifier] {
            #expect(!text.lowercased().contains("later"), "\"\(text)\" must not offer later versions")
        }
    }
}
