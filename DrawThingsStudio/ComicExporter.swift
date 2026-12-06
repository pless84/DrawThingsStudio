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

    var errorDescription: String? {
        switch self {
        case .renderFailed(let p): return "Could not render page \(p) for export."
        case .encodeFailed(let p): return "Could not encode page \(p) as JPEG."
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

    /// ComicInfo.xml first, then `0001.jpg`… (JPEG quality 0.9 at `dpi`).
    static func cbzData(pages: [RenderablePage], metadata: ComicExportMetadata, dpi: Int) throws -> Data {
        var zip = ZipWriter()
        zip.addFile(name: "ComicInfo.xml", data: Data(comicInfoXML(metadata).utf8))
        let scale = CGFloat(dpi) / 72
        for (i, page) in pages.enumerated() {
            guard let image = ComicPageRenderer.renderImage(page, scale: scale) else {
                throw ComicExportError.renderFailed(page: i + 1)
            }
            let rep = NSBitmapImageRep(cgImage: image)
            guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else {
                throw ComicExportError.encodeFailed(page: i + 1)
            }
            zip.addFile(name: pageFileName(i), data: jpeg)
        }
        return zip.finalize()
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

    private static func escape(_ s: String) -> String {
        var out = ""
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default: out.append(ch)
            }
        }
        return out
    }
}
