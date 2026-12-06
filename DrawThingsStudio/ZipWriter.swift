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

    private var body = Data()
    private var entries: [Entry] = []

    init() {}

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

    mutating func addFile(name: String, data: Data) {
        let nameData = Data(name.utf8)
        precondition(nameData.count <= Int(UInt16.max), "ZipWriter: file name too long")
        precondition(entries.count < Int(UInt16.max), "ZipWriter: too many entries (no ZIP64)")
        precondition(data.count <= Int(UInt32.max) && body.count <= Int(UInt32.max),
                     "ZipWriter: archive exceeds 4 GB (no ZIP64)")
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
        precondition(body.count <= Int(UInt32.max), "ZipWriter: archive exceeds 4 GB (no ZIP64)")
        entries.append(entry)
    }

    func finalize() -> Data {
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
        precondition(out.count <= Int(UInt32.max), "ZipWriter: archive exceeds 4 GB (no ZIP64)")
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
    mutating func appendLE16(_ v: UInt16) {
        append(UInt8(v & 0xFF)); append(UInt8(v >> 8))
    }
    mutating func appendLE32(_ v: UInt32) {
        appendLE16(UInt16(v & 0xFFFF)); appendLE16(UInt16(v >> 16))
    }
}
