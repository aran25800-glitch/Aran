#if os(iOS)
//
//  DylibInjector.swift
//  Aran
//
//  dylib injection for pending IPAs (Seal/ElleKit-equivalent feature):
//  unzip the .ipa, copy the chosen .dylib into the app's Frameworks/
//  folder, add an LC_LOAD_DYLIB load command pointing at
//  @executable_path/Frameworks/<name> to the main executable, and rezip.
//  The result replaces the pending .ipa, so the normal sign+install flow
//  re-signs everything (including the injected dylib) afterwards.
//
//  Mach-O patching uses the padding after the load commands: most App
//  Store / decrypted binaries carry enough slack for one extra dylib
//  command. When there is no room we fail with a clear error instead of
//  shifting sections (which would break code-signature offsets).
//
//  Copyright © 2026 Aran Contributors. All rights reserved.
//

import Foundation
import SideSign

enum DylibInjectorError: LocalizedError
{
    case invalidIPA
    case invalidDylib
    case alreadyInjected(String)
    case noHeaderSpace
    case unsupportedMachO

    var errorDescription: String?
    {
        switch self
        {
        case .invalidIPA:
            return NSLocalizedString("This file is not a valid .ipa package.", comment: "")
        case .invalidDylib:
            return NSLocalizedString("This file is not a valid .dylib.", comment: "")
        case .alreadyInjected(let name):
            return String(format: NSLocalizedString("%@ is already injected into this app.", comment: ""), name)
        case .noHeaderSpace:
            return NSLocalizedString("This app's executable has no room for another load command, so the dylib cannot be injected.", comment: "")
        case .unsupportedMachO:
            return NSLocalizedString("This app's executable format is not supported for injection.", comment: "")
        }
    }
}

enum DylibInjector
{
    /// Injects `dylibURL` into the .ipa at `ipaURL`, replacing it in place.
    /// Runs synchronously; call off the main actor.
    static func inject(dylibURL: URL, intoIPAAt ipaURL: URL) throws
    {
        let fileManager = FileManager.default
        let dylibName = dylibURL.lastPathComponent
        guard dylibName.lowercased().hasSuffix(".dylib") else {
            throw DylibInjectorError.invalidDylib
        }

        let tempDir = fileManager.temporaryDirectory
            .appendingPathComponent("DylibInject-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: tempDir) }
        try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let appURL: URL
        do
        {
            appURL = try fileManager.unzipAppBundle(at: ipaURL, to: tempDir)
        }
        catch
        {
            throw DylibInjectorError.invalidIPA
        }

        guard let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Info.plist")),
              let executableName = info["CFBundleExecutable"] as? String else {
            throw DylibInjectorError.invalidIPA
        }
        let executableURL = appURL.appendingPathComponent(executableName)

        let frameworksURL = appURL.appendingPathComponent("Frameworks", isDirectory: true)
        try fileManager.createDirectory(at: frameworksURL, withIntermediateDirectories: true)
        let destinationURL = frameworksURL.appendingPathComponent(dylibName)
        if fileManager.fileExists(atPath: destinationURL.path)
        {
            throw DylibInjectorError.alreadyInjected(dylibName)
        }
        try fileManager.copyItem(at: dylibURL, to: destinationURL)

        let loadPath = "@executable_path/Frameworks/\(dylibName)"
        var executableData = try Data(contentsOf: executableURL)
        try patchMachO(&executableData, addingLoadCommandFor: loadPath)
        try executableData.write(to: executableURL)

        let newIPAURL = try fileManager.zipAppBundle(at: appURL, compressionLevel: .none)
        _ = try fileManager.replaceItemAt(ipaURL, withItemAt: newIPAURL)
    }

    // MARK: - Mach-O patching

    private static let fatMagic: UInt32 = 0xCAFEBABE
    private static let fatMagic64: UInt32 = 0xCAFEBABF
    private static let machMagic64: UInt32 = 0xFEEDFACF
    private static let lcLoadDylib: UInt32 = 0x0C

    private static func patchMachO(_ data: inout Data, addingLoadCommandFor loadPath: String) throws
    {
        guard data.count >= 4 else { throw DylibInjectorError.unsupportedMachO }
        let magic = data.readUInt32BE(at: 0)
        if magic == fatMagic || magic == fatMagic64
        {
            let is64 = magic == fatMagic64
            let archCount = Int(data.readUInt32BE(at: 4))
            let entrySize = is64 ? 32 : 20
            var patchedAny = false
            for index in 0..<archCount
            {
                let entryOffset = 8 + index * entrySize
                guard entryOffset + entrySize <= data.count else {
                    throw DylibInjectorError.unsupportedMachO
                }
                let sliceOffset: Int
                if is64
                {
                    sliceOffset = Int(data.readUInt64BE(at: entryOffset + 8))
                }
                else
                {
                    sliceOffset = Int(data.readUInt32BE(at: entryOffset + 8))
                }
                try patchThinMachO(&data, at: sliceOffset, loadPath: loadPath)
                patchedAny = true
            }
            guard patchedAny else { throw DylibInjectorError.unsupportedMachO }
        }
        else
        {
            try patchThinMachO(&data, at: 0, loadPath: loadPath)
        }
    }

    private static func patchThinMachO(_ data: inout Data, at offset: Int, loadPath: String) throws
    {
        // mach_header_64: magic, cputype, cpusubtype, filetype, ncmds,
        // sizeofcmds, flags, reserved (8 x UInt32 = 32 bytes), little-endian.
        guard offset + 32 <= data.count,
              data.readUInt32LE(at: offset) == machMagic64 else {
            throw DylibInjectorError.unsupportedMachO
        }
        let ncmds = Int(data.readUInt32LE(at: offset + 16))
        let sizeofcmds = Int(data.readUInt32LE(at: offset + 20))
        let commandsStart = offset + 32
        let commandsEnd = commandsStart + sizeofcmds

        // Already injected?
        var cursor = commandsStart
        for _ in 0..<ncmds
        {
            guard cursor + 8 <= data.count else { throw DylibInjectorError.unsupportedMachO }
            let cmd = data.readUInt32LE(at: cursor)
            let cmdSize = Int(data.readUInt32LE(at: cursor + 4))
            guard cmdSize >= 8 else { throw DylibInjectorError.unsupportedMachO }
            if cmd == lcLoadDylib, cmdSize > 24
            {
                let nameOffset = Int(data.readUInt32LE(at: cursor + 8))
                if nameOffset < cmdSize
                {
                    let nameStart = cursor + nameOffset
                    let nameEnd = min(cursor + cmdSize, data.count)
                    let existing = String(decoding: data[nameStart..<nameEnd], as: UTF8.self)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                    if existing == loadPath
                    {
                        throw DylibInjectorError.alreadyInjected((loadPath as NSString).lastPathComponent)
                    }
                }
            }
            cursor += cmdSize
        }

        // dylib_command: cmd, cmdsize, name.offset, timestamp,
        // current_version, compatibility_version (6 x UInt32) + path,
        // padded to 8-byte alignment.
        let pathBytes = Array(loadPath.utf8) + [0]
        let commandSize = (24 + pathBytes.count + 7) & ~7

        // The new command must fit in the slack between the end of the
        // load commands and the first section's file offset. Use the
        // smallest nonzero section offset we can find; fall back to
        // requiring zero padding right after the commands.
        let slackEnd = firstSectionOffset(in: data, commandsStart: commandsStart, ncmds: ncmds) ?? commandsEnd
        guard commandsEnd + commandSize <= slackEnd,
              commandsEnd + commandSize <= data.count else {
            throw DylibInjectorError.noHeaderSpace
        }
        // Slack must be zero padding (not live data) to be safe to claim.
        for index in commandsEnd..<(commandsEnd + commandSize)
        {
            guard data[index] == 0 else { throw DylibInjectorError.noHeaderSpace }
        }

        var command = Data(count: commandSize)
        command.writeUInt32LE(lcLoadDylib, at: 0)
        command.writeUInt32LE(UInt32(commandSize), at: 4)
        command.writeUInt32LE(24, at: 8)   // name offset
        command.writeUInt32LE(2, at: 12)   // timestamp
        command.writeUInt32LE(0, at: 16)   // current version
        command.writeUInt32LE(0, at: 20)   // compatibility version
        command.replaceSubrange(24..<(24 + pathBytes.count), with: pathBytes)

        data.replaceSubrange(commandsEnd..<(commandsEnd + commandSize), with: command)
        data.writeUInt32LE(UInt32(ncmds + 1), at: offset + 16)
        data.writeUInt32LE(UInt32(sizeofcmds + commandSize), at: offset + 20)
    }

    /// Smallest nonzero file offset of any section in any LC_SEGMENT_64,
    /// i.e. where header slack ends. nil when no segment declares one.
    private static func firstSectionOffset(in data: Data, commandsStart: Int, ncmds: Int) -> Int?
    {
        let lcSegment64: UInt32 = 0x19
        var cursor = commandsStart
        var result: Int?
        for _ in 0..<ncmds
        {
            guard cursor + 8 <= data.count else { return result }
            let cmd = data.readUInt32LE(at: cursor)
            let cmdSize = Int(data.readUInt32LE(at: cursor + 4))
            guard cmdSize >= 8 else { return result }
            if cmd == lcSegment64, cmdSize >= 72
            {
                // segment_command_64: ... nsects at +64, flags at +68,
                // then section_64 entries (80 bytes each), offset at +48.
                let nsects = Int(data.readUInt32LE(at: cursor + 64))
                for section in 0..<nsects
                {
                    let sectionOffset = cursor + 72 + section * 80
                    guard sectionOffset + 52 <= cursor + cmdSize,
                          sectionOffset + 52 <= data.count else { break }
                    let fileOffset = Int(data.readUInt32LE(at: sectionOffset + 48))
                    if fileOffset > 0
                    {
                        result = min(result ?? fileOffset, fileOffset)
                    }
                }
            }
            cursor += cmdSize
        }
        return result
    }
}

private extension Data
{
    func readUInt32LE(at offset: Int) -> UInt32
    {
        var value: UInt32 = 0
        for index in 0..<4
        {
            value |= UInt32(self[offset + index]) << (8 * index)
        }
        return value
    }

    func readUInt32BE(at offset: Int) -> UInt32
    {
        var value: UInt32 = 0
        for index in 0..<4
        {
            value = (value << 8) | UInt32(self[offset + index])
        }
        return value
    }

    func readUInt64BE(at offset: Int) -> UInt64
    {
        var value: UInt64 = 0
        for index in 0..<8
        {
            value = (value << 8) | UInt64(self[offset + index])
        }
        return value
    }

    mutating func writeUInt32LE(_ value: UInt32, at offset: Int)
    {
        for index in 0..<4
        {
            self[offset + index] = UInt8((value >> (8 * index)) & 0xFF)
        }
    }
}
#endif
