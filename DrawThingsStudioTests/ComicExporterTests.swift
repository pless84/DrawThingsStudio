import XCTest
import CoreGraphics
@testable import DrawThingsStudio

final class ComicExporterTests: XCTestCase {

    // MARK: - Helpers

    private func u16(_ d: Data, _ o: Int) -> Int {
        Int(d[d.startIndex + o]) | Int(d[d.startIndex + o + 1]) << 8
    }
    private func u32(_ d: Data, _ o: Int) -> Int {
        u16(d, o) | u16(d, o + 2) << 16
    }

    private struct CDEntry { let name: String; let method: Int; let crc: UInt32; let size: Int; let offset: Int; let flags: Int }

    private func eocdOffsets(_ d: Data) -> [Int] {
        var r: [Int] = []
        let sig: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
        guard d.count >= 4 else { return r }
        for i in 0...(d.count - 4) where Array(d[(d.startIndex + i)..<(d.startIndex + i + 4)]) == sig { r.append(i) }
        return r
    }

    private func centralDirectory(_ d: Data) -> [CDEntry] {
        let e = eocdOffsets(d)[0]
        let count = u16(d, e + 10)
        var o = u32(d, e + 16)
        var out: [CDEntry] = []
        for _ in 0..<count {
            XCTAssertEqual(u32(d, o), 0x02014B50)
            let nameLen = u16(d, o + 28), extraLen = u16(d, o + 30), commentLen = u16(d, o + 32)
            let name = String(decoding: d[(d.startIndex + o + 46)..<(d.startIndex + o + 46 + nameLen)], as: UTF8.self)
            out.append(CDEntry(name: name, method: u16(d, o + 10), crc: UInt32(u32(d, o + 16)),
                               size: u32(d, o + 24), offset: u32(d, o + 42), flags: u16(d, o + 8)))
            o += 46 + nameLen + extraLen + commentLen
        }
        return out
    }

    private func entryData(_ d: Data, _ e: CDEntry) -> Data {
        let o = e.offset
        XCTAssertEqual(u32(d, o), 0x04034B50)
        let start = o + 30 + u16(d, o + 26) + u16(d, o + 28)
        return d.subdata(in: (d.startIndex + start)..<(d.startIndex + start + e.size))
    }

    private func solidImage(_ gray: CGFloat) -> CGImage {
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: gray, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return ctx.makeImage()!
    }

    private func page(_ size: CGSize = CGSize(width: 120, height: 180)) -> RenderablePage {
        RenderablePage(pageSize: size, panels: [
            RenderablePanel(slot: CGRect(x: 10, y: 10, width: 100, height: 160), image: solidImage(0.4),
                            cropZoom: 1, cropOffset: .zero, balloons: [])
        ])
    }

    private func meta(title: String = "T", rtl: Bool = false, number: Int? = nil, pages: Int = 1) -> ComicExportMetadata {
        ComicExportMetadata(title: title, series: "S", number: number, rtl: rtl, pageCount: pages)
    }

    // MARK: - ZIP

    func testCRC32KnownVector() {
        XCTAssertEqual(ZipWriter.crc32(Data("123456789".utf8)), 0xCBF43926)
        XCTAssertEqual(ZipWriter.crc32(Data()), 0)
    }

    func testZipStructure() throws {
        var z = ZipWriter()
        try z.addFile(name: "a.txt", data: Data("hello".utf8))
        try z.addFile(name: "b.txt", data: Data("world!".utf8))
        let d = try z.finalize()
        XCTAssertEqual(Array(d.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
        let eocds = eocdOffsets(d)
        XCTAssertEqual(eocds.count, 1)
        XCTAssertEqual(u16(d, eocds[0] + 10), 2)
        XCTAssertEqual(u16(d, eocds[0] + 8), 2)
        XCTAssertEqual(u16(d, eocds[0] + 20), 0) // comment length
        let cd = centralDirectory(d)
        XCTAssertEqual(cd.map(\.name), ["a.txt", "b.txt"])
        XCTAssertTrue(cd.allSatisfy { $0.method == 0 && $0.flags & 0x800 != 0 })
        XCTAssertEqual(cd[0].crc, ZipWriter.crc32(Data("hello".utf8)))
        // CD size/offset consistent with EOCD
        let e = eocds[0]
        XCTAssertEqual(u32(d, e + 16) + u32(d, e + 12), e)
    }

    func testZipRoundTripViaFoundation() throws {
        var z = ZipWriter()
        let payload = Data((0..<5000).map { UInt8($0 % 251) })
        try z.addFile(name: "first.bin", data: payload)
        try z.addFile(name: "second.txt", data: Data("x".utf8))
        let d = try z.finalize()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString).zip")
        try d.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let back = try Data(contentsOf: url)
        let cd = centralDirectory(back)
        XCTAssertEqual(entryData(back, cd[0]), payload)
        XCTAssertEqual(entryData(back, cd[1]), Data("x".utf8))
    }

    /// Past the size limit (4 GB in the app, no ZIP64) adding a file throws and leaves the archive
    /// as it was, so the archive that is finalized holds only the files that fit.
    func testZipOverSizeLimitThrowsAndKeepsArchive() throws {
        var z = ZipWriter(maxArchiveSize: 200)
        try z.addFile(name: "a.txt", data: Data("hello".utf8))                  // 40 bytes
        XCTAssertThrowsError(try z.addFile(name: "b.bin", data: Data(count: 500))) {
            XCTAssertEqual($0 as? ZipWriter.Error, .archiveTooLarge)
        }
        let d = try z.finalize()
        XCTAssertEqual(centralDirectory(d).map(\.name), ["a.txt"])
    }

    func testZipFinalizeOverSizeLimitThrows() throws {
        var z = ZipWriter(maxArchiveSize: 100)
        try z.addFile(name: "a.txt", data: Data("hello".utf8))                  // 40 bytes of 113 in all
        XCTAssertThrowsError(try z.finalize()) { XCTAssertEqual($0 as? ZipWriter.Error, .archiveTooLarge) }
    }

    func testZipTooManyEntriesThrows() throws {
        var z = ZipWriter(maxEntries: 2)
        try z.addFile(name: "a", data: Data())
        try z.addFile(name: "b", data: Data())
        XCTAssertThrowsError(try z.addFile(name: "c", data: Data())) {
            XCTAssertEqual($0 as? ZipWriter.Error, .tooManyEntries)
        }
        XCTAssertEqual(centralDirectory(try z.finalize()).count, 2)
    }

    func testZipNameTooLongThrows() {
        var z = ZipWriter()
        XCTAssertThrowsError(try z.addFile(name: String(repeating: "n", count: 70_000), data: Data())) {
            XCTAssertEqual($0 as? ZipWriter.Error, .nameTooLong)
        }
    }

    // MARK: - ComicInfo

    func testComicInfoEscapesXML() {
        let xml = ComicExporter.comicInfoXML(meta(title: "Tom & Jerry <1> \"q\" 'a'", rtl: true))
        XCTAssertTrue(xml.contains("Tom &amp; Jerry &lt;1&gt; &quot;q&quot; &apos;a&apos;"))
        XCTAssertTrue(xml.contains("YesAndRightToLeft"))
        XCTAssertTrue(xml.hasPrefix("<?xml version=\"1.0\" encoding=\"utf-8\"?>"))
        XCTAssertFalse(xml.contains("<Number>"))
        XCTAssertTrue(ComicExporter.comicInfoXML(meta(rtl: false)).contains("<Manga>No</Manga>"))
        XCTAssertTrue(ComicExporter.comicInfoXML(meta(number: 3)).contains("<Number>3</Number>"))
    }

    func testComicInfoEscapesAmpersandWithCombiningMark() {
        // "&" followed by a combining acute is one Character but two scalars; it must still be escaped.
        let xml = ComicExporter.comicInfoXML(meta(title: "A &\u{301} B <\u{301}"))
        // Byte search: ";" + U+0301 is one grapheme, so Character-based `contains` cannot see "&amp;".
        let bytes = Data(xml.utf8)
        XCTAssertNotNil(bytes.range(of: Data("&amp;".utf8)))
        XCTAssertNil(bytes.range(of: Data("&\u{301}".utf8)), "no raw ampersand left")
        XCTAssertTrue(xml.contains("<Title>A &amp;\u{301} B &lt;\u{301}</Title>"))
    }

    func testComicInfoStripsIllegalControlChars() {
        let title = "A\u{0}B\u{8}C\u{B}D\u{C}E\u{E}F\u{1F}G\tH\nI\rJ"
        let xml = ComicExporter.comicInfoXML(meta(title: title))
        XCTAssertTrue(xml.contains("<Title>ABCDEFG\tH\nI\rJ</Title>"))
        for c in [0x0, 0x8, 0xB, 0xC, 0xE, 0x1F] {
            XCTAssertFalse(xml.unicodeScalars.contains { $0.value == UInt32(c) }, "U+\(String(c, radix: 16))")
        }
    }

    func testComicInfoKeepsUnicode() throws {
        let title = "Café – 夜"
        var z = ZipWriter()
        try z.addFile(name: "ComicInfo.xml", data: Data(ComicExporter.comicInfoXML(meta(title: title)).utf8))
        let d = try z.finalize()
        let e = centralDirectory(d)[0]
        let text = try XCTUnwrap(String(data: entryData(d, e), encoding: .utf8))
        XCTAssertTrue(text.contains("<Title>Café – 夜</Title>"))
    }

    // MARK: - CBZ / PDF

    func testPageFileName() {
        XCTAssertEqual(ComicExporter.pageFileName(0), "0001.jpg")
        XCTAssertEqual(ComicExporter.pageFileName(11), "0012.jpg")
        XCTAssertEqual(ComicExporter.pageFileName(9999), "10000.jpg")
    }

    func testCBZHasComicInfoAndOrderedPages() throws {
        let d = try ComicExporter.cbzData(pages: [page(), page(), page()], metadata: meta(pages: 3), dpi: 72)
        let cd = centralDirectory(d)
        XCTAssertEqual(cd.map(\.name), ["ComicInfo.xml", "0001.jpg", "0002.jpg", "0003.jpg"])
        for e in cd.dropFirst() {
            XCTAssertEqual(Array(entryData(d, e).prefix(2)), [0xFF, 0xD8])
        }
    }

    /// An export too big for a CBZ is an error the user sees, not a crash.
    func testCBZOverSizeLimitThrowsExportError() {
        XCTAssertThrowsError(try ComicExporter.cbzData(pages: [page(), page()], metadata: meta(pages: 2),
                                                       dpi: 72, maxArchiveSize: 1_000)) {
            XCTAssertEqual($0 as? ComicExportError, .archiveTooLarge)
            XCTAssertTrue(($0 as? LocalizedError)?.errorDescription?.contains("DPI") == true)
        }
    }

    func testCBZWithTooManyPagesThrowsPageCountError() {
        XCTAssertThrowsError(try ComicExporter.cbzData(pages: [page(), page()], metadata: meta(pages: 2),
                                                       dpi: 72, maxEntries: 2)) {
            XCTAssertEqual($0 as? ComicExportError, .tooManyPages)
            XCTAssertFalse(($0 as? LocalizedError)?.errorDescription?.contains("4 GB") ?? true)
        }
    }

    func testZipDefaultEntryLimitAvoidsZip64Marker() throws {
        var z = ZipWriter()
        for i in 0..<65_534 { try z.addFile(name: "\(i)", data: Data()) }
        XCTAssertThrowsError(try z.addFile(name: "x", data: Data())) {
            XCTAssertEqual($0 as? ZipWriter.Error, .tooManyEntries)
        }
        let d = try z.finalize()
        XCTAssertEqual(u16(d, eocdOffsets(d)[0] + 10), 65_534)
    }

    func testPDFPageCount() throws {
        let sizes = [CGSize(width: 120, height: 180), CGSize(width: 200, height: 100)]
        let data = ComicExporter.pdfData(pages: sizes.map { page($0) }, title: "Hello")
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let doc = try XCTUnwrap(CGPDFDocument(provider))
        XCTAssertEqual(doc.numberOfPages, 2)
        for (i, s) in sizes.enumerated() {
            let box = try XCTUnwrap(doc.page(at: i + 1)).getBoxRect(.mediaBox)
            XCTAssertEqual(box.size.width, s.width, accuracy: 0.01)
            XCTAssertEqual(box.size.height, s.height, accuracy: 0.01)
        }
    }
}
