//
//  MachOLinkedLibraries.swift
//  TurtleSonic
//
//  Reads the dynamic libraries/frameworks a Mach-O executable links against by
//  parsing its load commands directly (no shelling out to otool). Used by the
//  audio-capability classifier: a main executable that links AVKit, MediaPlayer
//  or CoreAudio is a hint that the app plays or records sound.
//
//  Pure logic: `parse` works on bytes supplied through a closure, so tests can
//  feed it synthetic Mach-O images.
//

import Foundation

nonisolated enum MachOLinkedLibraries {

    private static let machOMagic64: UInt32 = 0xfeed_facf
    private static let fatMagic: UInt32 = 0xcafe_babe
    private static let fatMagic64: UInt32 = 0xcafe_babf
    private static let cpuTypeARM64: UInt32 = 0x0100_000C

    private static let loadDylib: UInt32 = 0x0C
    private static let loadWeakDylib: UInt32 = 0x8000_0018
    private static let reexportDylib: UInt32 = 0x8000_001F
    private static let lazyLoadDylib: UInt32 = 0x20

    /// Sanity cap so a corrupt header can't make us read gigabytes.
    private static let maxLoadCommandBytes = 1 << 20

    /// Install names (e.g. "/System/Library/Frameworks/AVKit.framework/Versions/A/AVKit")
    /// of every library the executable links, or `[]` if the file isn't a 64-bit
    /// Mach-O (or fat file containing one).
    static func linkedLibraries(atPath path: String) -> [String] {
        guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        return parse { offset, count in
            do {
                try handle.seek(toOffset: offset)
                return try handle.read(upToCount: count)
            } catch {
                return nil
            }
        }
    }

    /// - Parameter read: returns up to `count` bytes starting at absolute file `offset`.
    static func parse(read: (_ offset: UInt64, _ count: Int) -> Data?) -> [String] {
        guard let head = read(0, 4096), head.count >= 8 else { return [] }

        var sliceOffset: UInt64 = 0
        let bigEndianMagic = value32(head, at: 0, bigEndian: true)
        if bigEndianMagic == fatMagic || bigEndianMagic == fatMagic64 {
            let is64 = bigEndianMagic == fatMagic64
            let archCount = Int(value32(head, at: 4, bigEndian: true) ?? 0)
            let entrySize = is64 ? 32 : 20
            var chosen: UInt64?
            for index in 0..<min(archCount, 8) {
                let base = 8 + index * entrySize
                guard let cpuType = value32(head, at: base, bigEndian: true) else { break }
                let offset: UInt64
                if is64 {
                    guard let high = value32(head, at: base + 8, bigEndian: true),
                          let low = value32(head, at: base + 12, bigEndian: true) else { break }
                    offset = UInt64(high) << 32 | UInt64(low)
                } else {
                    guard let value = value32(head, at: base + 8, bigEndian: true) else { break }
                    offset = UInt64(value)
                }
                if chosen == nil || cpuType == cpuTypeARM64 { chosen = offset }
                if cpuType == cpuTypeARM64 { break }
            }
            guard let chosen else { return [] }
            sliceOffset = chosen
        }

        guard let header = read(sliceOffset, 32), header.count >= 32,
              value32(header, at: 0, bigEndian: false) == machOMagic64,
              let commandCount = value32(header, at: 16, bigEndian: false),
              let commandsSize = value32(header, at: 20, bigEndian: false),
              Int(commandsSize) <= maxLoadCommandBytes,
              let commands = read(sliceOffset + 32, Int(commandsSize)) else { return [] }

        var libraries: [String] = []
        var cursor = 0
        for _ in 0..<commandCount {
            guard let command = value32(commands, at: cursor, bigEndian: false),
                  let commandSize = value32(commands, at: cursor + 4, bigEndian: false),
                  commandSize >= 8, cursor + Int(commandSize) <= commands.count else { break }
            if command == loadDylib || command == loadWeakDylib
                || command == reexportDylib || command == lazyLoadDylib,
               let nameOffset = value32(commands, at: cursor + 8, bigEndian: false),
               Int(nameOffset) < Int(commandSize) {
                let start = commands.startIndex + cursor + Int(nameOffset)
                let end = commands.startIndex + cursor + Int(commandSize)
                let bytes = commands[start..<end].prefix { $0 != 0 }
                if let name = String(bytes: bytes, encoding: .utf8) {
                    libraries.append(name)
                }
            }
            cursor += Int(commandSize)
        }
        return libraries
    }

    private static func value32(_ data: Data, at offset: Int, bigEndian: Bool) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let base = data.startIndex + offset
        let raw = (UInt32(data[base]), UInt32(data[base + 1]), UInt32(data[base + 2]), UInt32(data[base + 3]))
        return bigEndian
            ? raw.0 << 24 | raw.1 << 16 | raw.2 << 8 | raw.3
            : raw.3 << 24 | raw.2 << 16 | raw.1 << 8 | raw.0
    }
}
