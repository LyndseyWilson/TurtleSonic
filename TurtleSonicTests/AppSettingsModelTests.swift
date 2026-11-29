import Foundation
import Testing

struct AppSettingsModelTests {

    private func decode(_ json: String) throws -> AppSettings {
        try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
    }

    @Test func oldSettingsShapeStillDecodesAndKeepsLoggingFlag() throws {
        // settings.json as written before 0.1.0: only `loggingEnabled`.
        let settings = try decode(#"{"loggingEnabled":true}"#)
        #expect(settings.loggingEnabled == true)
        #expect(settings.appVolumes.isEmpty)
        #expect(settings.appOverrides.isEmpty)
    }

    @Test func emptyObjectDecodesToDefaults() throws {
        #expect(try decode("{}") == AppSettings())
    }

    @Test func roundTripPreservesEverything() throws {
        var settings = AppSettings()
        settings.loggingEnabled = true
        settings.appVolumes = ["com.spotify.client": 0.3, "/Applications/Foo.app": 1.5]
        settings.appOverrides = ["com.hnc.Discord": .include, "com.apple.Music": .exclude]

        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(AppSettings.self, from: data) == settings)
    }

    @Test func unknownOverrideValuesAndAutoEntriesAreDropped() throws {
        let settings = try decode(#"""
        {"loggingEnabled":true,
         "appOverrides":{"a":"include","b":"banana","c":"auto","d":"exclude"}}
        """#)
        #expect(settings.appOverrides == ["a": .include, "d": .exclude])
        #expect(settings.loggingEnabled == true)
    }

    @Test func wrongTypedFieldDoesNotDiscardTheRest() throws {
        let settings = try decode(#"{"loggingEnabled":true,"appVolumes":"oops","appOverrides":[1,2]}"#)
        #expect(settings.loggingEnabled == true)
        #expect(settings.appVolumes.isEmpty)
        #expect(settings.appOverrides.isEmpty)
    }

    @Test func encodedOverridesAreHumanReadableStrings() throws {
        var settings = AppSettings()
        settings.appOverrides = ["x": .exclude]
        let json = String(decoding: try JSONEncoder().encode(settings), as: UTF8.self)
        #expect(json.contains(#""x":"exclude""#))
    }
}
