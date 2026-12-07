//
//  ZipWriter.swift
//  DrawThingsStudio
//
//  Minimal in-memory ZIP writer (stored / method 0, no ZIP64). The sandboxed app cannot spawn
//  zip/ditto, so CBZ export builds the archive itself.
//

import Foundation

nonisolated struct ZipWriter {

    private struct Entry {
        let name: Data
        let crc: UInt32
        let size: UInt32
        let offset: UInt32
        let dosTime: UInt16
        let dosDate: UInt16
    }

    /// Why a file could not be added or the archive finished (stored ZIP, no ZIP64).
    enum Error: Swift.Error, Equatable {
        case nameTooLong
        case tooManyEntries
        case archiveTooLarge
    }

    private var body = Data()
    private var entries: [Entry] = []
    private let maxArchiveSize: Int
    private let maxEntries: Int

    /// Most entries a ZIP without ZIP64 can hold: an entry count of 0xFFFF marks a ZIP64 archive.
    static let defaultMaxEntries = Int(UInt16.max) - 1

    /// The limits default to what a ZIP without ZIP64 can hold; tests pass smaller ones.
    init(maxArchiveSize: Int = Int(UInt32.max), maxEntries: Int = ZipWriter.defaultMaxEntries) {
        self.maxArchiveSize = maxArchiveSize
        self.maxEntries = maxEntries
    }

    private static let localHeaderSize = 30
    private static let centralHeaderSize = 46
    private static let endRecordSize = 22

    // MARK: - CRC-32 (IEEE, poly 0xEDB88320)

    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in data { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }

    // MARK: - Writing

    /// Throws, leaving the archive unchanged, if the name is too long, there are already
    /// `maxEntries` files, or the file would take the entries past `maxArchiveSize`.
    mutating func addFile(name: String, data: Data) throws {
        let nameData = Data(name.utf8)
        guard nameData.count <= Int(UInt16.max) else { throw Error.nameTooLong }
        guard entries.count < maxEntries else { throw Error.tooManyEntries }
        guard body.count + Self.localHeaderSize + nameData.count + data.count <= maxArchiveSize else {
            throw Error.archiveTooLarge
        }
        let (dosTime, dosDate) = Self.dosDateTime(Date())
        let entry = Entry(name: nameData, crc: Self.crc32(data), size: UInt32(data.count),
                          offset: UInt32(body.count), dosTime: dosTime, dosDate: dosDate)

        body.appendLE32(0x04034B50)
        body.appendLE16(20)              // version needed
        body.appendLE16(0x0800)          // flags: UTF-8 names
        body.appendLE16(0)               // method: stored
        body.appendLE16(dosTime)
        body.appendLE16(dosDate)
        body.appendLE32(entry.crc)
        body.appendLE32(entry.size)      // compressed
        body.appendLE32(entry.size)      // uncompressed
        body.appendLE16(UInt16(nameData.count))
        body.appendLE16(0)               // extra length
        body.append(nameData)
        body.append(data)
        entries.append(entry)
    }

    /// Throws `archiveTooLarge` if the central directory takes the archive past `maxArchiveSize`.
    func finalize() throws -> Data {
        let centralSize = entries.reduce(0) { $0 + Self.centralHeaderSize + $1.name.count }
        guard body.count + centralSize + Self.endRecordSize <= maxArchiveSize else {
            throw Error.archiveTooLarge
        }
        var out = body
        let cdOffset = out.count
        for e in entries {
            out.appendLE32(0x02014B50)
            out.appendLE16(20)           // version made by
            out.appendLE16(20)           // version needed
            out.appendLE16(0x0800)
            out.appendLE16(0)
            out.appendLE16(e.dosTime)
            out.appendLE16(e.dosDate)
            out.appendLE32(e.crc)
            out.appendLE32(e.size)
            out.appendLE32(e.size)
            out.appendLE16(UInt16(e.name.count))
            out.appendLE16(0)            // extra
            out.appendLE16(0)            // comment
            out.appendLE16(0)            // disk number
            out.appendLE16(0)            // internal attrs
            out.appendLE32(0)            // external attrs
            out.appendLE32(e.offset)
            out.append(e.name)
        }
        let cdSize = out.count - cdOffset
        out.appendLE32(0x06054B50)
        out.appendLE16(0)
        out.appendLE16(0)
        out.appendLE16(UInt16(entries.count))
        out.appendLE16(UInt16(entries.count))
        out.appendLE32(UInt32(cdSize))
        out.appendLE32(UInt32(cdOffset))
        out.appendLE16(0)                // comment length
        return out
    }

    // MARK: - DOS date/time (local time)

    private static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = min(max((c.year ?? 1980) - 1980, 0), 127)
        let d = UInt16(year << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        let t = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | ((c.second ?? 0) / 2))
        return (t, d)
    }
}

private extension Data {
    nonisolated mutating func appendLE16(_ v: UInt16) {
        append(UInt8(v & 0xFF)); append(UInt8(v >> 8))
    }
    nonisolated mutating func appendLE32(_ v: UInt32) {
        appendLE16(UInt16(v & 0xFFFF)); appendLE16(UInt16(v >> 16))
    }
}
