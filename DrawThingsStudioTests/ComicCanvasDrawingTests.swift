import XCTest
import SwiftUI
import CoreGraphics
@testable import DrawThingsStudio

/// The Comic editor draws pages through a SwiftUI Canvas (`ComicCanvasDrawing`). This checks that
/// path is upright and unmirrored, i.e. matches `ComicPageRenderer.renderImage` used by export.
@MainActor
final class ComicCanvasDrawingTests: XCTestCase {

    /// 10×20 image: top half red, bottom half blue.
    private func twoToneImage() -> CGImage {
        let ctx = CGContext(data: nil, width: 10, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 10, height: 10))      // CG bottom = image bottom
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 10, width: 10, height: 10))     // CG top = image top
        return ctx.makeImage()!
    }

    /// RGBA of the pixel at (x, y), y measured from the top.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        var buf = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = CGContext(data: &buf, width: image.width, height: image.height, bitsPerComponent: 8,
                            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let i = (y * image.width + x) * 4
        return (buf[i], buf[i + 1], buf[i + 2])
    }

    func testCanvasPathIsUprightLikeRenderer() throws {
        // Panel fills the left half only, so a horizontal mirror would also be detected.
        let page = RenderablePage(pageSize: CGSize(width: 100, height: 200), panels: [
            RenderablePanel(slot: CGRect(x: 0, y: 0, width: 50, height: 100), image: twoToneImage(),
                            cropZoom: 1, cropOffset: .zero, balloons: [])
        ])
        let view = Canvas { context, _ in
            ComicCanvasDrawing.draw(page, in: context, scale: 1)
        }
        .frame(width: 100, height: 200)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let canvasImage = try XCTUnwrap(renderer.cgImage)
        let exportImage = try XCTUnwrap(ComicPageRenderer.renderImage(page, scale: 1))

        for image in [exportImage, canvasImage] {
            XCTAssertEqual(image.width, 100)
            let top = pixel(image, 25, 20)
            let bottom = pixel(image, 25, 80)
            let outside = pixel(image, 75, 150)
            XCTAssertGreaterThan(top.r, 200); XCTAssertLessThan(top.b, 60)
            XCTAssertGreaterThan(bottom.b, 200); XCTAssertLessThan(bottom.r, 60)
            XCTAssertGreaterThan(outside.r, 200); XCTAssertGreaterThan(outside.g, 200); XCTAssertGreaterThan(outside.b, 200)
        }
    }
}
