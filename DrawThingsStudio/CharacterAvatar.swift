//
//  CharacterAvatar.swift
//  DrawThingsStudio
//
//  Small round avatars cut from a character's reference image
//

import AppKit
import Vision

/// Crops a character's reference image to a face for small avatars. The reference image is
/// usually a wide character sheet with several full-body views; filled into a small circle it
/// shows only tiny figures. Avatars are made off the main actor and cached.
enum CharacterAvatar {
    /// Pixel side of the cached avatar images (sharp at 2× for the largest avatar).
    static let side: CGFloat = 128

    /// A square around `face` (top-left origin, pixels): `scale` times the face's larger side,
    /// moved down a little to take in the chin, kept inside the image.
    static func cropRect(around face: CGRect, in size: CGSize, scale: CGFloat = 2.0) -> CGRect {
        let limit = min(size.width, size.height)
        let side = min(max(face.width, face.height) * scale, limit)
        var x = face.midX - side / 2
        var y = face.midY + face.height * 0.1 - side / 2
        x = min(max(x, 0), size.width - side)
        y = min(max(y, 0), size.height - side)
        return CGRect(x: x, y: y, width: side, height: side)
    }

    /// Without a face: the largest square at the top centre (a head is usually near the top).
    static func fallbackRect(in size: CGSize) -> CGRect {
        let side = min(size.width, size.height)
        return CGRect(x: (size.width - side) / 2, y: 0, width: side, height: side)
    }

    /// The largest face's box in top-left pixel coordinates, from Vision's normalized,
    /// bottom-left boxes.
    static func largestFace(in boxes: [CGRect], imageSize size: CGSize) -> CGRect? {
        boxes
            .map { box in
                CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height,
                       width: box.width * size.width, height: box.height * size.height)
            }
            .max { $0.width * $0.height < $1.width * $1.height }
    }

    // MARK: - Images

    private static let cache = NSCache<NSString, NSImage>()

    static func cacheKey(for data: Data) -> NSString {
        "\(data.count)-\(data.hashValue)" as NSString
    }

    /// The avatar already made for `data`, if any.
    static func cached(for data: Data) -> NSImage? {
        cache.object(forKey: cacheKey(for: data))
    }

    /// The avatar for `data`: cropped to the largest face, or the top centre without one.
    static func avatar(for data: Data) async -> NSImage? {
        let key = cacheKey(for: data)
        if let image = cache.object(forKey: key) { return image }
        let made = await Task.detached(priority: .utility) { () -> NSImage? in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            let size = CGSize(width: image.width, height: image.height)
            let request = VNDetectFaceRectanglesRequest()
            try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            let boxes = (request.results ?? []).map(\.boundingBox)
            let rect = largestFace(in: boxes, imageSize: size).map { cropRect(around: $0, in: size) }
                ?? fallbackRect(in: size)
            guard let cropped = image.cropping(to: rect.integral) else { return nil }
            return scaled(cropped)
        }.value
        if let made { cache.setObject(made, forKey: key) }
        return made
    }

    private static func scaled(_ image: CGImage) -> NSImage {
        let side = Int(Self.side)
        guard image.width > side,
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let small = context.makeImage() else {
            return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        }
        return NSImage(cgImage: small, size: NSSize(width: side, height: side))
    }
}
