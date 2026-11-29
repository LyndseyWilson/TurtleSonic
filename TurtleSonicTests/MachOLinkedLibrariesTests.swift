import Foundation
import Testing

struct MachOLinkedLibrariesTests {

    private static func le32(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xff), UInt8(value >> 8 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 24 & 0xff)]
    }

    private static func be32(_ value: UInt32) -> [UInt8] { le32(value).reversed() }

    private static func dylibCommand(_ cmd: UInt32, name: String) -> [UInt8] {
        let nameBytes = Array(name.utf8) + [0]
        let unpadded = 24 + nameBytes.count
        let size = (unpadded + 7) / 8 * 8
        var bytes = le32(cmd) + le32(UInt32(size)) + le32(24) + le32(0) + le32(0) + le32(0)
        bytes += nameBytes
        bytes += [UInt8](repeating: 0, count: size - bytes.count)
        return bytes
    }

    /// A minimal 64-bit Mach-O image: header + the given load commands.
    private static func machO(commands: [[UInt8]]) -> [UInt8] {
        let body = commands.flatMap { $0 }
        return le32(0xfeed_facf) + le32(0x0100_000C) + le32(0) + le32(2)
            + le32(UInt32(commands.count)) + le32(UInt32(body.count)) + le32(0) + le32(0) + body
    }

    private static func reader(_ bytes: [UInt8]) -> (UInt64, Int) -> Data? {
        { offset, count in
            guard Int(offset) < bytes.count else { return nil }
            return Data(bytes[Int(offset)..<min(bytes.count, Int(offset) + count)])
        }
    }

    @Test func readsDylibLoadCommandsOnly() {
        let image = Self.machO(commands: [
            [UInt8](Self.le32(0x19) + Self.le32(8)),  // LC_SEGMENT_64-like command that must be skipped
            Self.dylibCommand(0x0C, name: "/System/Library/Frameworks/AVKit.framework/Versions/A/AVKit"),
            Self.dylibCommand(0x8000_0018, name: "/usr/lib/libweak.dylib"),
            Self.dylibCommand(0x8000_001F, name: "/usr/lib/libreexport.dylib"),
        ])
        #expect(MachOLinkedLibraries.parse(read: Self.reader(image)) == [
            "/System/Library/Frameworks/AVKit.framework/Versions/A/AVKit",
            "/usr/lib/libweak.dylib",
            "/usr/lib/libreexport.dylib",
        ])
    }

    @Test func picksTheArm64SliceOfAFatFile() {
        let x86 = Self.machO(commands: [Self.dylibCommand(0x0C, name: "/usr/lib/x86only.dylib")])
        let arm = Self.machO(commands: [Self.dylibCommand(0x0C, name: "/usr/lib/CoreAudio")])
        let x86Offset: UInt32 = 256
        let armOffset: UInt32 = 1024
        var file = Self.be32(0xcafe_babe) + Self.be32(2)
        file += Self.be32(0x0100_0007) + Self.be32(3) + Self.be32(x86Offset) + Self.be32(UInt32(x86.count)) + Self.be32(8)
        file += Self.be32(0x0100_000C) + Self.be32(0) + Self.be32(armOffset) + Self.be32(UInt32(arm.count)) + Self.be32(8)
        file += [UInt8](repeating: 0, count: Int(x86Offset) - file.count)
        file += x86
        file += [UInt8](repeating: 0, count: Int(armOffset) - file.count)
        file += arm
        #expect(MachOLinkedLibraries.parse(read: Self.reader(file)) == ["/usr/lib/CoreAudio"])
    }

    @Test func garbageAndTruncatedInputYieldNothing() {
        #expect(MachOLinkedLibraries.parse(read: Self.reader([])) == [])
        #expect(MachOLinkedLibraries.parse(read: Self.reader(Array("#!/bin/sh\necho hi\n".utf8))) == [])
        let image = Self.machO(commands: [Self.dylibCommand(0x0C, name: "/usr/lib/libfoo.dylib")])
        // Header claims more commands than the data holds: must not crash or read past the end.
        #expect(MachOLinkedLibraries.parse(read: Self.reader(Array(image.prefix(40)))) == [])
    }

    @Test func nonexistentPathYieldsNothing() {
        #expect(MachOLinkedLibraries.linkedLibraries(atPath: "/definitely/not/a/real/binary") == [])
    }

    @Test func realSystemBinaryLinksLibSystem() {
        let libraries = MachOLinkedLibraries.linkedLibraries(atPath: "/bin/ls")
        #expect(libraries.contains { $0.hasSuffix("libSystem.B.dylib") })
    }

    @Test func shortNameStripsPath() {
        #expect(AppAudioMetadataReader.shortName(
            ofInstallName: "/System/Library/Frameworks/CoreAudio.framework/Versions/A/CoreAudio"
        ) == "CoreAudio")
    }
}
