//
//  CharacterAvatarTests.swift
//  DrawThingsStudioTests
//

import XCTest
import AppKit
@testable import DrawThingsStudio

final class CharacterAvatarTests: XCTestCase {
    private let sheet = CGSize(width: 1536, height: 1024)

    func testCropIsASquareTwiceTheFaceAroundIt() {
        let face = CGRect(x: 300, y: 200, width: 100, height: 120)
        let rect = CharacterAvatar.cropRect(around: face, in: sheet)
        XCTAssertEqual(rect.width, 240)
        XCTAssertEqual(rect.height, 240)
        XCTAssertEqual(rect.midX, face.midX)
        XCTAssertEqual(rect.midY, face.midY + 12, accuracy: 0.001)   // a little below, for the chin
    }

    func testCropStaysInsideTheImage() {
        let corner = CharacterAvatar.cropRect(around: CGRect(x: 0, y: 0, width: 80, height: 80), in: sheet)
        XCTAssertEqual(corner.origin, .zero)
        let farCorner = CharacterAvatar.cropRect(around: CGRect(x: 1500, y: 1000, width: 30, height: 20), in: sheet)
        XCTAssertEqual(farCorner.maxX, sheet.width)
        XCTAssertEqual(farCorner.maxY, sheet.height)
    }

    func testCropOfAHugeFaceIsCappedAtTheShortSide() {
        let rect = CharacterAvatar.cropRect(around: CGRect(x: 100, y: 100, width: 900, height: 900), in: sheet)
        XCTAssertEqual(rect.width, 1024)
        XCTAssertTrue(CGRect(origin: .zero, size: sheet).contains(rect))
    }

    func testFallbackIsTheTopCentreSquare() {
        XCTAssertEqual(CharacterAvatar.fallbackRect(in: sheet), CGRect(x: 256, y: 0, width: 1024, height: 1024))
        XCTAssertEqual(CharacterAvatar.fallbackRect(in: CGSize(width: 600, height: 900)),
                       CGRect(x: 0, y: 0, width: 600, height: 600))
    }

    func testLargestFaceFlipsVisionBoxesToTopLeftPixels() {
        let boxes = [
            CGRect(x: 0.1, y: 0.8, width: 0.05, height: 0.05),   // small face near the top
            CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.15)     // larger face
        ]
        let face = CharacterAvatar.largestFace(in: boxes, imageSize: sheet)
        XCTAssertEqual(face?.minX ?? 0, 768, accuracy: 0.001)
        XCTAssertEqual(face?.minY ?? 0, (1 - 0.65) * 1024, accuracy: 0.001)
        XCTAssertEqual(face?.width ?? 0, 153.6, accuracy: 0.001)
        XCTAssertNil(CharacterAvatar.largestFace(in: [], imageSize: sheet))
    }

    func testAvatarOfAFacelessSheetIsASmallSquareAndCached() async throws {
        let data = try XCTUnwrap(Self.pngData(width: 600, height: 400))
        XCTAssertNil(CharacterAvatar.cached(for: data))
        let avatar = await CharacterAvatar.avatar(for: data)
        let cg = try XCTUnwrap(avatar?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(cg.width, Int(CharacterAvatar.side))
        XCTAssertEqual(cg.height, Int(CharacterAvatar.side))
        XCTAssertNotNil(CharacterAvatar.cached(for: data))
    }

    func testAvatarOfUnreadableDataIsNil() async {
        let avatar = await CharacterAvatar.avatar(for: Data("not an image".utf8))
        XCTAssertNil(avatar)
    }

    private static func pngData(width: Int, height: Int) -> Data? {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = rep.flatMap(NSGraphicsContext.init(bitmapImageRep:))
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep?.representation(using: .png, properties: [:])
    }
}
