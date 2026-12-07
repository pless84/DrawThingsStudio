//
//  ComicExporter.swift
//  DrawThingsStudio
//
//  PDF (vector lettering) and CBZ (ZIP of JPEG pages + ComicInfo.xml) export of rendered comic pages.
//  Declared nonisolated so export can run in a background Task.
//

import AppKit
import CoreGraphics
import Foundation

nonisolated struct ComicExportMetadata: Sendable {
    let title: String
    let series: String
    let number: Int?
    let rtl: Bool
    let pageCount: Int
}

nonisolated enum ComicExportError: LocalizedError, Equatable {
    /// `page` is 1-based.
    case renderFailed(page: Int)
    case encodeFailed(page: Int)
    /// The CBZ would pass the 4 GB a ZIP without ZIP64 holds.
    case archiveTooLarge
    /// The CBZ would hold more files than a ZIP without ZIP64 holds (65,534).
    case tooManyPages

    var errorDescription: String? {
        switch self {
        case .renderFailed(let p): return "Could not render page \(p) for export."
        case .encodeFailed(let p): return "Could not encode page \(p) as JPEG."
        case .archiveTooLarge:
            return "The comic is too large for a CBZ file (over 4 GB). Export one chapter at a time or lower the export DPI."
        case .tooManyPages:
            return "The comic has too many pages for a CBZ file (over 65,533). Export one chapter at a time."
        }
    }
}

nonisolated enum ComicExporter {

    /// One PDF page per `RenderablePage` at `pageSize` points. An empty array yields a PDF with no pages.
    static func pdfData(pages: [RenderablePage], title: String) -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else {
            preconditionFailure("ComicExporter: could not create PDF data consumer")
        }
        var defaultBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        let info: [CFString: Any] = [
            kCGPDFContextTitle: title,
            kCGPDFContextCreator: "Draw Things Studio"
        ]
        guard let ctx = CGContext(consumer: consumer, mediaBox: &defaultBox, info as CFDictionary) else {
            preconditionFailure("ComicExporter: could not create PDF context")
        }
        for page in pages {
            var box = CGRect(origin: .zero, size: page.pageSize)
            let pageInfo = [kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary
            ctx.beginPDFPage(pageInfo)
            ComicPageRenderer.draw(page, in: ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    /// ComicInfo.xml first, then `0001.jpg`… (JPEG quality 0.9 at `dpi`). Throws
    /// `archiveTooLarge` past `maxArchiveSize` and `tooManyPages` past `maxEntries` files (the ZIP
    /// limits; tests pass smaller ones).
    static func cbzData(pages: [RenderablePage], metadata: ComicExportMetadata, dpi: Int,
                        maxArchiveSize: Int = Int(UInt32.max),
                        maxEntries: Int = ZipWriter.defaultMaxEntries) throws -> Data {
        do {
            return try buildCBZ(pages: pages, metadata: metadata, dpi: dpi,
                                zip: ZipWriter(maxArchiveSize: maxArchiveSize, maxEntries: maxEntries))
        } catch ZipWriter.Error.tooManyEntries {
            throw ComicExportError.tooManyPages
        } catch is ZipWriter.Error {
            throw ComicExportError.archiveTooLarge      // too large; names are fixed and short
        }
    }

    private static func buildCBZ(pages: [RenderablePage], metadata: ComicExportMetadata, dpi: Int,
                                 zip: ZipWriter) throws -> Data {
        var zip = zip
        try zip.addFile(name: "ComicInfo.xml", data: Data(comicInfoXML(metadata).utf8))
        let scale = CGFloat(dpi) / 72
        for (i, page) in pages.enumerated() {
            // Release each full-resolution bitmap before rendering the next page.
            let jpeg: Data = try autoreleasepool {
                guard let image = ComicPageRenderer.renderImage(page, scale: scale) else {
                    throw ComicExportError.renderFailed(page: i + 1)
                }
                let rep = NSBitmapImageRep(cgImage: image)
                guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else {
                    throw ComicExportError.encodeFailed(page: i + 1)
                }
                return jpeg
            }
            try zip.addFile(name: pageFileName(i), data: jpeg)
        }
        return try zip.finalize()
    }

    static func comicInfoXML(_ m: ComicExportMetadata) -> String {
        var lines = [
            "<?xml version=\"1.0\" encoding=\"utf-8\"?>",
            "<ComicInfo xmlns:xsd=\"http://www.w3.org/2001/XMLSchema\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\">",
            "  <Title>\(escape(m.title))</Title>",
            "  <Series>\(escape(m.series))</Series>"
        ]
        if let n = m.number { lines.append("  <Number>\(n)</Number>") }
        lines.append("  <PageCount>\(m.pageCount)</PageCount>")
        lines.append("  <Manga>\(m.rtl ? "YesAndRightToLeft" : "No")</Manga>")
        lines.append("</ComicInfo>")
        return lines.joined(separator: "\n") + "\n"
    }

    /// 0-based index → "0001.jpg". Indexes past 9998 keep growing digits.
    static func pageFileName(_ index: Int) -> String {
        String(format: "%04d.jpg", index + 1)
    }

    /// XML-escapes per Unicode scalar (so "&" followed by a combining mark is still escaped) and
    /// drops control characters that are illegal in XML 1.0 (U+0000–U+0008, U+000B, U+000C,
    /// U+000E–U+001F) and the noncharacters U+FFFE and U+FFFF. Tab, LF and CR are kept.
    private static func escape(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            switch scalar {
            case "&": out.append(contentsOf: "&amp;".unicodeScalars)
            case "<": out.append(contentsOf: "&lt;".unicodeScalars)
            case ">": out.append(contentsOf: "&gt;".unicodeScalars)
            case "\"": out.append(contentsOf: "&quot;".unicodeScalars)
            case "'": out.append(contentsOf: "&apos;".unicodeScalars)
            case "\t", "\n", "\r": out.append(scalar)
            default:
                if scalar.value < 0x20 || scalar.value == 0xFFFE || scalar.value == 0xFFFF { continue }
                out.append(scalar)
            }
        }
        return String(out)
    }
}
