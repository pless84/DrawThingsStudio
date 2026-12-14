//
//  PoseReference.swift
//  DrawThingsStudio
//
//  A scene's pose reference: an image whose layout and poses the panel starts from,
//  sent to Draw Things as the img2img canvas.
//

import AppKit

enum PoseReference {
    /// `data` scaled to fill `width`×`height` pixels and centre-cropped, so the canvas matches
    /// the panel's generation size without distorting the figures. nil if `data` isn't an image.
    static func canvas(from data: Data, width: Int, height: Int) -> NSImage? {
        guard width > 0, height > 0,
              let source = NSImage(data: data),
              let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let sw = CGFloat(cg.width), sh = CGFloat(cg.height)
        let scale = max(CGFloat(width) / sw, CGFloat(height) / sh)
        let drawn = CGSize(width: sw * scale, height: sh * scale)
        let origin = CGPoint(x: (CGFloat(width) - drawn.width) / 2, y: (CGFloat(height) - drawn.height) / 2)

        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(origin: origin, size: drawn))
        guard let result = context.makeImage() else { return nil }
        return NSImage(cgImage: result, size: NSSize(width: width, height: height))
    }
}
