import XCTest
import CoreGraphics
@testable import DrawThingsStudio

final class ComicPageRendererTests: XCTestCase {

    // MARK: - Helpers

    /// Solid-colour test image.
    private func solidImage(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    /// Pixel sampler. Rather than trusting the source image's own layout (row order, byte order,
    /// alpha placement), the image is redrawn into a bitmap whose format we own: sRGB, 8 bits per
    /// component, RGBA, premultiplied-last. In a CGBitmapContext the first row in memory is the
    /// TOP row of the drawn image, so `(x, y)` here are top-left-origin pixel coordinates — the
    /// same convention as page coordinates. All sampled pixels are opaque (the page is filled
    /// white), so premultiplication does not change the values; components are returned 0…1.
    private func pixel(_ image: CGImage, x: Int, y: Int) -> (r: Double, g: Double, b: Double) {
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let i = (y * w + x) * 4
        return (Double(data[i]) / 255, Double(data[i + 1]) / 255, Double(data[i + 2]) / 255)
    }

    // MARK: - Tests

    func testRendersNonBlankPage() throws {
        let red = solidImage(width: 100, height: 100, r: 1, g: 0, b: 0)
        // Slot deliberately off-centre vertically so a missing/double flip would be caught.
        let panel = RenderablePanel(slot: CGRect(x: 50, y: 40, width: 100, height: 100), image: red,
                                    cropZoom: 1, cropOffset: .zero, balloons: [])
        let page = RenderablePage(pageSize: CGSize(width: 200, height: 300), panels: [panel])
        let img = try XCTUnwrap(ComicPageRenderer.renderImage(page, scale: 1))
        XCTAssertEqual(img.width, 200)
        XCTAssertEqual(img.height, 300)

        let c = pixel(img, x: 100, y: 90)
        XCTAssertGreaterThan(c.r, 0.9)
        XCTAssertLessThan(c.g, 0.1)
        XCTAssertLessThan(c.b, 0.1)

        let margin = pixel(img, x: 10, y: 10)
        XCTAssertGreaterThan(margin.r, 0.98)
        XCTAssertGreaterThan(margin.g, 0.98)
        XCTAssertGreaterThan(margin.b, 0.98)

        // Mirror position of the slot centre under a vertical flip must be white.
        let mirrored = pixel(img, x: 100, y: 210)
        XCTAssertGreaterThan(mirrored.g, 0.98)
    }

    func testMissingImageRendersPlaceholder() throws {
        let panel = RenderablePanel(slot: CGRect(x: 20, y: 20, width: 160, height: 160), image: nil,
                                    cropZoom: 1, cropOffset: .zero, balloons: [])
        let page = RenderablePage(pageSize: CGSize(width: 200, height: 300), panels: [panel])
        let img = try XCTUnwrap(ComicPageRenderer.renderImage(page, scale: 1))
        // Sample just off the exact centre so the "Missing image" label glyphs are avoided.
        let c = pixel(img, x: 100, y: 50)
        XCTAssertEqual(c.r, 0.85, accuracy: 0.03)
        XCTAssertEqual(c.g, 0.85, accuracy: 0.03)
        XCTAssertEqual(c.b, 0.85, accuracy: 0.03)
    }

    func testLongTextShrinksThenGrowsBalloon() {
        let text = String(repeating: "word ", count: 80)   // 400 characters
        XCTAssertEqual(text.count, 400)
        XCTAssertEqual(ComicPageRenderer.fittedFontSize(text: text, in: CGSize(width: 100, height: 40)), 7)

        let balloon = RenderableBalloon(kind: .speech, text: text,
                                        frame: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.2),
                                        tail: CGPoint(x: 0.3, y: 0.6))
        let fitted = ComicPageRenderer.balloonFrameFitting(balloon, panelSize: CGSize(width: 200, height: 200))
        XCTAssertGreaterThan(fitted.height, 0.2)
        XCTAssertLessThanOrEqual(fitted.height, 0.6 + 1e-9)
        XCTAssertEqual(fitted.width, 0.5, accuracy: 1e-9)
    }

    private let longText = String(repeating: "word ", count: 80)
    private let tailPanel = CGSize(width: 200, height: 200)

    /// A balloon that the renderer grows over its own tail (outside the stored frame).
    private func grownAutoBalloon() -> RenderableBalloon {
        RenderableBalloon(kind: .speech, text: longText, frame: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.1),
                          tail: CGPoint(x: 0.3, y: 0.25))
    }

    /// A tail swallowed only because the balloon grew moves below it; one inside the stored frame
    /// is hidden on purpose.
    func testTailInsideGrownBalloonMovesBelowIt() throws {
        let b = grownAutoBalloon()
        let grown = ComicPageRenderer.layoutFrame(b, panelSize: tailPanel)
        XCTAssertTrue(grown.contains(b.tail), "precondition: the grown frame swallows the tail")
        let tail = try XCTUnwrap(ComicPageRenderer.drawnTails([b], panelSize: tailPanel)[0])
        XCTAssertEqual(tail.x, 0.3, accuracy: 1e-9)
        XCTAssertEqual(tail.y, grown.maxY + 0.03, accuracy: 1e-9)

        // A tail placed inside the balloon's stored frame hides it.
        let hidden = RenderableBalloon(kind: .speech, text: longText, frame: b.frame,
                                       tail: CGPoint(x: 0.3, y: 0.15))
        XCTAssertNil(ComicPageRenderer.drawnTails([hidden], panelSize: tailPanel)[0])

        let outside = RenderableBalloon(kind: .speech, text: "Hi", frame: b.frame, tail: CGPoint(x: 0.3, y: 0.6))
        XCTAssertEqual(ComicPageRenderer.drawnTails([outside], panelSize: tailPanel)[0], outside.tail)
    }

    /// A moved tail never ends under a balloon drawn later: it stops halfway to it, or is dropped.
    func testMovedTailStopsShortOfALaterBalloon() throws {
        let b = grownAutoBalloon()
        let grown = ComicPageRenderer.layoutFrame(b, panelSize: tailPanel)
        func later(atY y: CGFloat) -> RenderableBalloon {
            RenderableBalloon(kind: .speech, text: "Hi", frame: CGRect(x: 0.1, y: y, width: 0.5, height: 0.05),
                              tail: CGPoint(x: 0.3, y: 0.99))
        }
        let near = later(atY: grown.maxY + 0.02)
        let tail = try XCTUnwrap(ComicPageRenderer.drawnTails([b, near], panelSize: tailPanel)[0])
        XCTAssertEqual(tail.y, grown.maxY + 0.01, accuracy: 1e-9)
        XCTAssertFalse(near.frame.contains(tail))

        XCTAssertNil(ComicPageRenderer.drawnTails([b, later(atY: grown.maxY + 0.005)], panelSize: tailPanel)[0])
        // A balloon drawn earlier is underneath the tail and doesn't limit it.
        let underneath = try XCTUnwrap(ComicPageRenderer.drawnTails([near, b], panelSize: tailPanel)[1])
        XCTAssertEqual(underneath.y, grown.maxY + 0.03, accuracy: 1e-9)
    }

    /// A balloon at the panel bottom grows upward over a tail that points up: the tail moves just
    /// above the grown balloon (not down to the panel edge), and stops short of a later balloon.
    /// tailIsClear measures the tail as drawn: a thought tail's last circle reaches further than
    /// a speech wedge's point, both beside the tip and at the panel edge.
    func testTailIsClearUsesTheDrawnTailShape() {
        let panel = CGSize(width: 600, height: 900)
        let frame = CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.3)
        let tip = CGPoint(x: 0.4, y: 0.8)
        // 5 pt right of the tip: clear of the wedge's point, inside the last thought circle (≈9.5 pt).
        let beside = CGRect(x: (240.0 + 5) / 600, y: 0.78, width: 0.2, height: 0.04)
        XCTAssertTrue(ComicPageRenderer.tailIsClear(.speech, frame: frame, tip: tip, others: [(.speech, beside)], panelSize: panel))
        XCTAssertFalse(ComicPageRenderer.tailIsClear(.thought, frame: frame, tip: tip, others: [(.speech, beside)], panelSize: panel))
        XCTAssertTrue(ComicPageRenderer.tailIsClear(.thought, frame: frame, tip: tip, others: [], panelSize: panel))
        XCTAssertFalse(ComicPageRenderer.tailIsClear(.speech, frame: frame, tip: tip,
                                                     others: [(.speech, CGRect(x: 0.35, y: 0.75, width: 0.1, height: 0.1))],
                                                     panelSize: panel), "a balloon over the tip")

        // 3 pt from the left edge: a wedge fits, the last thought circle crosses the edge.
        let edgeTip = CGPoint(x: 3.0 / 600, y: 0.8)
        XCTAssertTrue(ComicPageRenderer.tailIsClear(.speech, frame: frame, tip: edgeTip, others: [], panelSize: panel))
        XCTAssertFalse(ComicPageRenderer.tailIsClear(.thought, frame: frame, tip: edgeTip, others: [], panelSize: panel))
        XCTAssertTrue(ComicPageRenderer.tailIsClear(.caption, frame: frame, tip: edgeTip, others: [(.speech, beside)], panelSize: panel))
    }

    /// A tail moved off a balloon grown to end just short of the panel bottom has no room: it is
    /// left out rather than drawn with its tip on the border. A stored tail on or past the border
    /// is drawn just inside it, a thought tail far enough in for its last circle.
    func testTailsWithoutRoomAtThePanelEdgeAreLeftOut() throws {
        let panel = CGSize(width: 600, height: 900)
        let text = String(repeating: "word ", count: 40)
        func balloon(y: Double, tail: CGPoint, kind: BalloonKind = .speech) -> RenderableBalloon {
            RenderableBalloon(kind: kind, text: text, frame: CGRect(x: 0.1, y: y, width: 0.5, height: 0.05), tail: tail)
        }
        // A frame whose grown layout ends between 0.97 and 1 (not clamped to the bottom).
        let y = try XCTUnwrap(stride(from: 0.5, through: 0.95, by: 0.002).first { y in
            let n = ComicPageRenderer.layoutFrame(balloon(y: y, tail: .zero), panelSize: panel)
            return n.maxY > 0.972 && n.maxY < 0.995
        }, "precondition: some frame grows to end just above the bottom")
        let grownMaxY = ComicPageRenderer.layoutFrame(balloon(y: y, tail: .zero), panelSize: panel).maxY
        // Below the stored frame, inside the grown one.
        let grown = balloon(y: y, tail: CGPoint(x: 0.35, y: (y + 0.05 + grownMaxY) / 2))
        XCTAssertEqual(ComicPageRenderer.drawnTails([grown], panelSize: panel), [nil],
                       "no room below: left out, not drawn on the border")

        // A stored tip on or past the border (saved by older versions) is drawn just inside it.
        let inset = ComicPageRenderer.tipInset
        for stored in [CGPoint(x: 0.3, y: 1), CGPoint(x: 0.3, y: 1.04)] {
            let onBorder = RenderableBalloon(kind: .speech, text: "Hi",
                                             frame: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.1), tail: stored)
            XCTAssertEqual(ComicPageRenderer.drawnTails([onBorder], panelSize: panel), [CGPoint(x: 0.3, y: 1 - inset)])
        }
        let corner = RenderableBalloon(kind: .speech, text: "Hi", frame: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.1),
                                       tail: CGPoint(x: -0.2, y: 0.6))
        XCTAssertEqual(ComicPageRenderer.drawnTails([corner], panelSize: panel), [CGPoint(x: inset, y: 0.6)])
        // A thought tip is kept far enough inside for its last circle.
        let thought = RenderableBalloon(kind: .thought, text: "Hi", frame: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.1),
                                        tail: CGPoint(x: 0.3, y: 1))
        let tip = try XCTUnwrap(ComicPageRenderer.drawnTails([thought], panelSize: panel)[0], "drawn just inside")
        XCTAssertLessThan(tip.y, 1 - inset, "further in than a speech tip")
        let thoughtFrame = ComicPageRenderer.layoutFrame(thought, panelSize: panel)
        XCTAssertFalse(ComicPageRenderer.tailIsClear(.thought, frame: thoughtFrame, tip: CGPoint(x: tip.x, y: tip.y + 0.003),
                                                     others: [], panelSize: panel), "no room any further out")
    }

    /// The tail is tested against what later balloons draw, not their frames: a wedge past the
    /// corner of a speech, shout or thought balloon's frame is clear of it, not of a caption's box.
    func testTailIsClearUsesTheOtherBalloonsOutlines() throws {
        let panel = CGSize(width: 600, height: 900)
        let frame = CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.1)
        let tip = CGPoint(x: 0.3, y: 0.35)
        // A frame whose top-left corner the wedge (pointing straight down at x = 0.3) crosses.
        let past = CGRect(x: 0.32, y: 0.22, width: 0.4, height: 0.2)
        XCTAssertFalse(ComicPageRenderer.tailIsClear(.speech, frame: frame, tip: tip, others: [(.caption, past)],
                                                     panelSize: panel), "a caption's box covers the wedge")
        for kind in [BalloonKind.speech, .shout, .thought] {
            XCTAssertTrue(ComicPageRenderer.tailIsClear(.speech, frame: frame, tip: tip, others: [(kind, past)],
                                                        panelSize: panel), "clear of the \(kind) outline")
        }
        XCTAssertFalse(ComicPageRenderer.tailIsClear(.speech, frame: frame, tip: tip,
                                                     others: [(.speech, CGRect(x: 0.25, y: 0.3, width: 0.1, height: 0.1))],
                                                     panelSize: panel), "an ellipse over the tip")

        // A cloud is fuller than an ellipse toward its frame's corners: a tip there, outside the
        // inscribed ellipse but inside the cloud, is covered by a thought balloon, not a speech one.
        let cloud = CGRect(x: 0.5, y: 0.5, width: 0.25, height: 1.0 / 6)          // 150 pt square
        let w = panel.width, h = panel.height
        let pts = CGRect(x: cloud.minX * w, y: cloud.minY * h, width: cloud.width * w, height: cloud.height * h)
        let hull = ComicPageRenderer.cloudHull(frame: pts)
        let corner = try XCTUnwrap(stride(from: 0.71, through: 0.99, by: 0.005).map { k in
            CGPoint(x: pts.midX - k * pts.width / 2, y: pts.midY - k * pts.height / 2)
        }.first { hull.contains($0) && hypot(($0.x - pts.midX) / (pts.width / 2), ($0.y - pts.midY) / (pts.height / 2)) > 1.02 },
            "precondition: a point in the cloud's corner bulge")
        let cornerTip = CGPoint(x: corner.x / w, y: corner.y / h)
        let above = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.1)                  // up and left: the wedge comes in on the diagonal
        XCTAssertTrue(ComicPageRenderer.tailIsClear(.speech, frame: above, tip: cornerTip, others: [(.speech, cloud)],
                                                    panelSize: panel), "clear of a speech ellipse")
        XCTAssertFalse(ComicPageRenderer.tailIsClear(.speech, frame: above, tip: cornerTip, others: [(.thought, cloud)],
                                                     panelSize: panel), "covered by the cloud")
    }

    /// The points of a thought balloon's lettering area (its edge, every r / 8, and its corners)
    /// that are outside its cloud as drawn in `frame`; none for a plain-ellipse cloud.
    private func letteringOutsideCloud(_ frame: CGRect, step: CGFloat = 8) -> [CGPoint] {
        let (body, bumps) = ComicPageRenderer.cloudParts(frame: frame)
        guard let r = bumps.first.map({ $0.width / 2 }) else { return [] }
        let text = ComicPageRenderer.textRect(for: .thought, in: frame)
        var points = [CGPoint(x: text.minX, y: text.minY), CGPoint(x: text.maxX, y: text.minY),
                      CGPoint(x: text.minX, y: text.maxY), CGPoint(x: text.maxX, y: text.maxY)]
        for x in stride(from: text.minX, through: text.maxX, by: r / step) {
            points += [CGPoint(x: x, y: text.minY), CGPoint(x: x, y: text.maxY)]
        }
        for y in stride(from: text.minY, through: text.maxY, by: r / step) {
            points += [CGPoint(x: text.minX, y: y), CGPoint(x: text.maxX, y: y)]
        }
        return points.filter { p in
            !(bumps.contains { hypot(p.x - $0.midX, p.y - $0.midY) <= r } || body.contains(p))
        }
    }

    /// A thought cloud stays inside its frame, however wide, flat or tall: its bumps overlap all
    /// the way round and stay within `cloudBumpLimit`, and the whole text area (the same as for
    /// speech) is inside the cloud, its edges between the bumps as well as its corners, at every
    /// aspect. A thin strip keeps its scallops with bigger bumps; only a hairline or a tiny frame
    /// gets a plain ellipse.
    func testCloudStaysInsideItsFrameAndHoldsItsText() throws {
        var shapes: [CGSize] = [CGSize(width: 150, height: 150), CGSize(width: 360, height: 48),
                                CGSize(width: 60, height: 220), CGSize(width: 200, height: 120),
                                CGSize(width: 40, height: 30), CGSize(width: 540, height: 72)]
        for w in stride(from: 20.0, through: 600, by: 23) {          // aspect sweep at a fixed height
            shapes.append(CGSize(width: w, height: 80))
        }
        var clouds = 0
        for size in shapes {
            let frame = CGRect(origin: CGPoint(x: 10, y: 20), size: size)
            let (body, bumps) = ComicPageRenderer.cloudParts(frame: frame)
            XCTAssertLessThanOrEqual(bumps.count, ComicPageRenderer.cloudBumpLimit, "\(size)")
            guard !bumps.isEmpty else { continue }
            clouds += 1
            XCTAssertGreaterThanOrEqual(bumps.count, 8, "\(size)")
            for bump in bumps {
                XCTAssertTrue(frame.insetBy(dx: -1e-6, dy: -1e-6).contains(bump), "\(size): \(bump) leaves the frame")
            }
            XCTAssertTrue(frame.insetBy(dx: -1e-6, dy: -1e-6).contains(body.boundingBoxOfPath), "\(size)")
            for (a, b) in zip(bumps, bumps.dropFirst() + bumps.prefix(1)) {
                XCTAssertLessThan(hypot(a.midX - b.midX, a.midY - b.midY), a.width, "\(size): neighbouring bumps overlap")
            }
            XCTAssertEqual(ComicPageRenderer.textRect(for: .thought, in: frame),
                           ComicPageRenderer.textRect(for: .speech, in: frame), "same lettering area as speech")
            XCTAssertEqual(letteringOutsideCloud(frame), [], "\(size): lettering outside the cloud")
        }
        XCTAssertGreaterThan(clouds, 20, "precondition: most shapes get a scalloped cloud")
        // Every aspect from tall to wide, finely: the valleys fall differently at each one.
        for aspect in stride(from: 0.3, through: 3, by: 0.01) {
            let frame = CGRect(x: 0, y: 0, width: 60 * aspect, height: 60)
            XCTAssertFalse(ComicPageRenderer.cloudParts(frame: frame).bumps.isEmpty, "\(frame.size): a cloud")
            XCTAssertEqual(letteringOutsideCloud(frame), [], "\(frame.size): lettering outside the cloud")
        }

        for size in [CGSize(width: 540, height: 18), CGSize(width: 744, height: 20)] {   // past the limit at r = h / 5;
                                                                                          // 744 × 20 at the radius cap
            let frame = CGRect(origin: .zero, size: size)
            let (_, bumps) = ComicPageRenderer.cloudParts(frame: frame)
            XCTAssertFalse(bumps.isEmpty, "\(size): still a cloud")
            XCTAssertLessThanOrEqual(bumps.count, ComicPageRenderer.cloudBumpLimit, "\(size)")
            XCTAssertGreaterThan(bumps[0].width / 2, size.height * 0.2, "\(size): bigger bumps")
            XCTAssertLessThanOrEqual(bumps[0].width / 2, size.height * ComicPageRenderer.cloudMaxBumpRadius + 1e-9, "\(size)")
            // Headroom under the limit, at the cap too: the count starts low enough for the
            // lettering check to add bumps (which it may; the drawn count only stays in the limit).
            let start = try XCTUnwrap(ComicPageRenderer.cloudStartingBumpCount(frame: frame), "\(size)")
            XCTAssertLessThanOrEqual(start, ComicPageRenderer.cloudBumpLimit - ComicPageRenderer.cloudBumpHeadroom,
                                     "\(size): room under the limit for the lettering check to add bumps")
            XCTAssertGreaterThanOrEqual(bumps.count, start, "\(size)")
            if size.width == 744 {
                XCTAssertEqual(bumps[0].width / 2 / size.height, ComicPageRenderer.cloudMaxBumpRadius, accuracy: 0.002,
                               "precondition: \(size) at the radius cap")
            }
            for bump in bumps {
                XCTAssertTrue(frame.insetBy(dx: -1e-6, dy: -1e-6).contains(bump), "\(size): \(bump) leaves the frame")
            }
            for (a, b) in zip(bumps, bumps.dropFirst() + bumps.prefix(1)) {
                XCTAssertLessThan(hypot(a.midX - b.midX, a.midY - b.midY), a.width, "\(size): neighbouring bumps overlap")
            }
        }
        // Thin strips, up to and past the radius cap and where they become plain ellipses.
        var nearCap = 0
        for height in [10.0, 40] {
            for aspect in stride(from: 25.0, through: 50, by: 0.5) {
                let frame = CGRect(x: 0, y: 0, width: height * aspect, height: height)
                guard let r = ComicPageRenderer.cloudParts(frame: frame).bumps.first.map({ $0.width / 2 }) else { continue }
                if r / height > ComicPageRenderer.cloudMaxBumpRadius - 0.01 { nearCap += 1 }
                XCTAssertEqual(letteringOutsideCloud(frame, step: 4), [], "\(frame.size): lettering outside the cloud")
            }
        }
        XCTAssertGreaterThan(nearCap, 3, "precondition: the sweep reaches the radius cap")
        for size in [CGSize(width: 600, height: 6), CGSize(width: 760, height: 20), CGSize(width: 1000, height: 20),
                     CGSize(width: 1, height: 1),
                     CGSize(width: 0, height: 40)] {
            let frame = CGRect(origin: .zero, size: size)
            let (body, bumps) = ComicPageRenderer.cloudParts(frame: frame)
            XCTAssertTrue(bumps.isEmpty, "\(size): a plain ellipse")
            XCTAssertEqual(body.boundingBoxOfPath, CGPath(ellipseIn: frame, transform: nil).boundingBoxOfPath, "\(size)")
        }
        // Thin strips and tiny frames still render.
        let thin = RenderablePanel(slot: CGRect(x: 0, y: 0, width: 600, height: 300), image: nil, cropZoom: 1,
                                   cropOffset: .zero,
                                   balloons: [RenderableBalloon(kind: .thought, text: "", frame: CGRect(x: 0, y: 0.5, width: 1, height: 0.01),
                                                                tail: CGPoint(x: 0.5, y: 0.9))])
        XCTAssertNotNil(ComicPageRenderer.renderImage(RenderablePage(pageSize: CGSize(width: 600, height: 300), panels: [thin]), scale: 1))
    }

    /// Clouds are cached by their whole frame: the same size elsewhere is the same cloud moved
    /// there, and asking again gives the same cloud.
    func testCloudsAreCachedByFrame() {
        let here = CGRect(x: 0, y: 0, width: 240, height: 150)
        let there = here.offsetBy(dx: 100, dy: 50)
        let a = ComicPageRenderer.cloudParts(frame: here).bumps
        let b = ComicPageRenderer.cloudParts(frame: there).bumps
        XCTAssertFalse(a.isEmpty)
        XCTAssertEqual(b.count, a.count)
        for (moved, bump) in zip(b, a) {
            XCTAssertEqual(moved.midX, bump.midX + 100, accuracy: 1e-6, "the same cloud, moved")
            XCTAssertEqual(moved.midY, bump.midY + 50, accuracy: 1e-6, "the same cloud, moved")
        }
        XCTAssertEqual(ComicPageRenderer.cloudParts(frame: here).bumps, a, "asked again")
        let hullHere = ComicPageRenderer.cloudHull(frame: here).boundingBoxOfPath
        let hullThere = ComicPageRenderer.cloudHull(frame: there).boundingBoxOfPath
        XCTAssertEqual(hullThere.midX, hullHere.midX + 100, accuracy: 1e-6)
        XCTAssertEqual(hullThere.midY, hullHere.midY + 50, accuracy: 1e-6)
        XCTAssertTrue(ComicPageRenderer.cloudParts(frame: CGRect(x: 0, y: 0, width: 600, height: 6)).bumps.isEmpty,
                      "a plain ellipse, cached too")
        XCTAssertTrue(ComicPageRenderer.cloudParts(frame: CGRect(x: 0, y: 0, width: 600, height: 6)).bumps.isEmpty)
    }

    /// The cloud as drawn (body and bumps merged) is filled everywhere it should be: in the body,
    /// where a bump overlaps the body (no holes from the merge), in a bump's outer half and between
    /// two bumps; and not past the bumps. The hull used for overlap tests contains every bump.
    func testDrawnCloudIsFilledWithoutHoles() throws {
        let blue = solidImage(width: 100, height: 100, r: 0, g: 0, b: 1)
        let frame = CGRect(x: 30, y: 30, width: 240, height: 150)          // in points; the slot is at the origin
        let balloon = RenderableBalloon(kind: .thought, text: "",
                                        frame: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.5), tail: CGPoint(x: 0.5, y: 0.35))
        let panel = RenderablePanel(slot: CGRect(x: 0, y: 0, width: 300, height: 300), image: blue, cropZoom: 1,
                                    cropOffset: .zero, balloons: [balloon])
        let img = try XCTUnwrap(ComicPageRenderer.renderImage(RenderablePage(pageSize: CGSize(width: 300, height: 300),
                                                                             panels: [panel]), scale: 1))
        let (_, bumps) = ComicPageRenderer.cloudParts(frame: frame)
        let r = try XCTUnwrap(bumps.first).width / 2
        func isWhite(_ p: CGPoint) -> Bool {
            let c = pixel(img, x: Int(p.x.rounded()), y: Int(p.y.rounded()))
            return c.r > 0.9 && c.g > 0.9 && c.b > 0.9
        }
        XCTAssertTrue(isWhite(CGPoint(x: frame.midX, y: frame.midY)), "body")
        for bump in bumps.enumerated().filter({ $0.offset % 4 == 0 }).map(\.element) {
            let c = CGPoint(x: bump.midX, y: bump.midY)
            let dx = c.x - frame.midX, dy = c.y - frame.midY, len = hypot(dx, dy)
            XCTAssertTrue(isWhite(c), "where bump \(c) overlaps the body")
            XCTAssertTrue(isWhite(CGPoint(x: c.x + dx / len * r * 0.5, y: c.y + dy / len * r * 0.5)), "bump \(c)'s outer half")
            XCTAssertFalse(isWhite(CGPoint(x: c.x + dx / len * r * 1.6, y: c.y + dy / len * r * 1.6)), "past bump \(c)")
        }
        for (a, b) in zip(bumps, bumps.dropFirst()) {
            XCTAssertTrue(isWhite(CGPoint(x: (a.midX + b.midX) / 2, y: (a.midY + b.midY) / 2)), "between two bumps")
        }
        for cloud in [frame, CGRect(x: 30, y: 150, width: 540, height: 18)] {
            let hull = ComicPageRenderer.cloudHull(frame: cloud)
            let bumps = ComicPageRenderer.cloudParts(frame: cloud).bumps
            XCTAssertFalse(bumps.isEmpty, "precondition: \(cloud) is a cloud")
            for bump in bumps {
                let r = bump.width / 2
                for k in 0..<8 {
                    let t = CGFloat(k) / 8 * 2 * .pi
                    XCTAssertTrue(hull.contains(CGPoint(x: bump.midX + cos(t) * r * 0.98, y: bump.midY + sin(t) * r * 0.98)),
                                  "\(cloud.size): the hull contains bump \(bump)")
                }
            }
        }

        // A thin strip, with its bigger bumps, is filled too.
        let strip = CGRect(x: 30, y: 150, width: 540, height: 18)
        let thin = RenderableBalloon(kind: .thought, text: "",
                                     frame: CGRect(x: 0.05, y: 0.5, width: 0.9, height: 0.06), tail: CGPoint(x: 0.5, y: 0.55))
        let wide = RenderablePanel(slot: CGRect(x: 0, y: 0, width: 600, height: 300), image: blue, cropZoom: 1,
                                   cropOffset: .zero, balloons: [thin])
        let thinImg = try XCTUnwrap(ComicPageRenderer.renderImage(RenderablePage(pageSize: CGSize(width: 600, height: 300),
                                                                                 panels: [wide]), scale: 2))
        func isWhiteThin(_ p: CGPoint) -> Bool {
            let c = pixel(thinImg, x: Int((p.x * 2).rounded()), y: Int((p.y * 2).rounded()))
            return c.r > 0.9 && c.g > 0.9 && c.b > 0.9
        }
        let stripBumps = ComicPageRenderer.cloudParts(frame: strip).bumps
        XCTAssertTrue(isWhiteThin(CGPoint(x: strip.midX, y: strip.midY)), "thin body")
        for bump in stripBumps where abs(bump.midX - strip.midX) < strip.width * 0.4 {
            let c = CGPoint(x: bump.midX, y: bump.midY), out: CGFloat = c.y < strip.midY ? -1 : 1
            XCTAssertTrue(isWhiteThin(c), "thin bump \(c)")
            XCTAssertFalse(isWhiteThin(CGPoint(x: c.x, y: c.y + out * bump.width / 2 * 1.6)), "past thin bump \(c)")
        }
        for (a, b) in zip(stripBumps, stripBumps.dropFirst()) {
            XCTAssertTrue(isWhiteThin(CGPoint(x: (a.midX + b.midX) / 2, y: (a.midY + b.midY) / 2)), "between two thin bumps")
        }
    }

    /// A thought tail's bubbles start at the cloud's edge, not inside it: toward a corner, the
    /// first bubble is clear of the cloud.
    func testThoughtTailStartsAtTheCloudsEdge() throws {
        let frame = CGRect(x: 100, y: 100, width: 150, height: 150)                 // a 150 pt square cloud
        // Toward a corner of a square and of a wide cloud (where the ray meets the flat bottom at a
        // slant, not along its normal), and off-centre on the wide one.
        let wide = CGRect(x: 100, y: 100, width: 400, height: 100)
        for (cloud, tip) in [(frame, CGPoint(x: frame.maxX + 40, y: frame.maxY + 40)),
                             (wide, CGPoint(x: wide.maxX + 40, y: wide.maxY + 40)),
                             (wide, CGPoint(x: wide.midX + 120, y: wide.maxY + 50))] {
            let hull = ComicPageRenderer.cloudHull(frame: cloud)
            let first = ComicPageRenderer.thoughtTailCircles(frame: cloud, to: tip)[0]
            XCTAssertFalse(hull.contains(CGPoint(x: first.midX, y: first.midY)), "\(cloud.size) \(tip): first bubble outside the cloud")
            // Where the ray from the centre to the tip leaves the cloud.
            let tipDistance = hypot(tip.x - cloud.midX, tip.y - cloud.midY)
            let ux = (tip.x - cloud.midX) / tipDistance, uy = (tip.y - cloud.midY) / tipDistance
            let reach = try XCTUnwrap(stride(from: 0.0, through: tipDistance, by: 0.05).first { d in
                !hull.contains(CGPoint(x: cloud.midX + d * ux, y: cloud.midY + d * uy))
            })
            if cloud == frame {
                XCTAssertGreaterThan(reach, 75 + 3, "precondition: the cloud reaches past the inscribed circle")
            }
            XCTAssertEqual(hypot(first.midX - cloud.midX, first.midY - cloud.midY), reach + (tipDistance - reach) / 3,
                           accuracy: 0.5, "\(cloud.size) \(tip): a third of the way from the cloud's edge to the tip")
        }
        // Straight down, the bubbles start at the bottom bumps' reach (the frame's edge).
        let below = ComicPageRenderer.thoughtTailCircles(frame: frame, to: CGPoint(x: frame.midX, y: frame.maxY + 90))
        XCTAssertEqual(below[0].midY, frame.maxY + 30, accuracy: 1e-6, "a third of the way from the frame's edge")
    }

    /// Auto-layout's tails are all drawn: none is left out for running under a later balloon or
    /// off the panel, in narrow, widened and full-width stacks, left-to-right and right-to-left.
    func testAutoLayoutTailsAreDrawn() {
        let panel = CGSize(width: 400, height: 300)
        for count in 1...5 {
            for words in [1, 6, 14] {
                for rtl in [false, true] {
                    let lines = (0..<count).map { i in
                        DialogueLine(speakerCharacterId: nil, speakerName: "A\(i)",
                                     text: Array(repeating: "word", count: words + i).joined(separator: " "),
                                     kind: i == 1 ? .thought : (i == 3 ? .shout : .speech))
                    }
                    let planned = ComicAutoLayout.planBalloons(narration: "Meanwhile.", dialogue: lines, rtl: rtl)
                    let balloons = planned.map { RenderableBalloon(kind: $0.kind, text: $0.text, frame: $0.frame, tail: $0.tail) }
                    let tails = ComicPageRenderer.drawnTails(balloons, panelSize: panel)
                    for (b, tail) in zip(balloons, tails) where b.kind != .caption {
                        XCTAssertNotNil(tail, "\(count) lines of \(words)+ words, rtl \(rtl): \(b.kind) tail left out")
                    }
                }
            }
        }
    }

    func testUpwardTailOfBottomBalloonStaysAbove() throws {
        let b = RenderableBalloon(kind: .speech, text: longText,
                                  frame: CGRect(x: 0.1, y: 0.85, width: 0.5, height: 0.1),
                                  tail: CGPoint(x: 0.3, y: 0.8))
        let grown = ComicPageRenderer.layoutFrame(b, panelSize: tailPanel)
        XCTAssertLessThan(grown.minY, 0.8, "precondition: the clamped balloon grows up over the tail")
        let tail = try XCTUnwrap(ComicPageRenderer.drawnTails([b], panelSize: tailPanel)[0])
        XCTAssertEqual(tail.x, 0.3, accuracy: 1e-9)
        XCTAssertEqual(tail.y, grown.minY - 0.03, accuracy: 1e-9)

        let above = RenderableBalloon(kind: .speech, text: "Hi",
                                      frame: CGRect(x: 0.1, y: grown.minY - 0.22, width: 0.5, height: 0.2),
                                      tail: CGPoint(x: 0.3, y: 0.01))
        XCTAssertEqual(ComicPageRenderer.layoutFrame(above, panelSize: tailPanel), above.frame,
                       "precondition: the balloon above is not grown")
        let stopped = try XCTUnwrap(ComicPageRenderer.drawnTails([b, above], panelSize: tailPanel)[0])
        XCTAssertEqual(stopped.y, grown.minY - 0.01, accuracy: 1e-9)
        XCTAssertFalse(above.frame.contains(stopped))

        // No room: a later balloon reaching into the gap above, or a balloon at the panel top.
        let overlapping = RenderableBalloon(kind: .speech, text: "Hi",
                                            frame: CGRect(x: 0.1, y: grown.minY - 0.1, width: 0.5, height: 0.2),
                                            tail: CGPoint(x: 0.3, y: 0.01))
        XCTAssertNil(ComicPageRenderer.drawnTails([b, overlapping], panelSize: tailPanel)[0])
        let atTop = RenderableBalloon(kind: .speech, text: longText,
                                      frame: CGRect(x: 0.1, y: 0, width: 0.5, height: 0.1),
                                      tail: CGPoint(x: 0.3, y: -0.05))
        XCTAssertNil(ComicPageRenderer.drawnTails([atTop], panelSize: tailPanel)[0])
    }

    func testShortTextKeepsMaxFont() {
        XCTAssertEqual(ComicPageRenderer.fittedFontSize(text: "Hi!", in: CGSize(width: 100, height: 40)), 14)
        let balloon = RenderableBalloon(kind: .speech, text: "Hi!",
                                        frame: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.2),
                                        tail: CGPoint(x: 0.3, y: 0.6))
        XCTAssertEqual(ComicPageRenderer.balloonFrameFitting(balloon, panelSize: CGSize(width: 200, height: 200)),
                       balloon.frame)
    }

    func testUSComicPageSize() {
        let p = StoryProject(name: "T", outputWidth: 1024, outputHeight: 1024)
        p.comicPageSize = "usComic"
        let size = ComicPageRenderer.pageSize(for: p)
        XCTAssertEqual(size.width, 477, accuracy: 0.001)
        XCTAssertEqual(size.height, 738, accuracy: 0.001)
    }

    func testBalloonDrawsWhiteOverImage() throws {
        let red = solidImage(width: 100, height: 100, r: 1, g: 0, b: 0)
        let balloon = RenderableBalloon(kind: .speech, text: "",
                                        frame: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
                                        tail: CGPoint(x: 0.9, y: 0.95))
        let panel = RenderablePanel(slot: CGRect(x: 0, y: 0, width: 200, height: 200), image: red,
                                    cropZoom: 1, cropOffset: .zero, balloons: [balloon])
        let img = try XCTUnwrap(ComicPageRenderer.renderImage(RenderablePage(pageSize: CGSize(width: 200, height: 200),
                                                                              panels: [panel]), scale: 2))
        XCTAssertEqual(img.width, 400)
        let centre = pixel(img, x: 200, y: 200)
        XCTAssertGreaterThan(centre.g, 0.98)     // white balloon fill
        let corner = pixel(img, x: 40, y: 40)
        XCTAssertLessThan(corner.g, 0.1)         // red image outside balloon
    }

    func testCropOffsetMovesImageEdgeToSlotEdge() {
        // 200×100 image: left half red, right half blue, into a 100×100 slot (aspect-fill → 200×100).
        let ctx = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
        let image = ctx.makeImage()!

        func render(offsetX: CGFloat) -> CGImage {
            let panel = RenderablePanel(slot: CGRect(x: 0, y: 0, width: 100, height: 100), image: image,
                                        cropZoom: 1, cropOffset: CGPoint(x: offsetX, y: 0), balloons: [])
            return ComicPageRenderer.renderImage(RenderablePage(pageSize: CGSize(width: 100, height: 100),
                                                                panels: [panel]), scale: 1)!
        }
        // +1: image's left edge meets slot's left edge → slot shows the red half.
        XCTAssertGreaterThan(pixel(render(offsetX: 1), x: 50, y: 50).r, 0.9)
        // −1: image's right edge meets slot's right edge → slot shows the blue half.
        XCTAssertGreaterThan(pixel(render(offsetX: -1), x: 50, y: 50).b, 0.9)
    }

    func testRenderImageFailsSoftly() {
        let page = RenderablePage(pageSize: CGSize(width: 100, height: 100), panels: [])
        XCTAssertNil(ComicPageRenderer.renderImage(page, scale: 0))
        XCTAssertNil(ComicPageRenderer.renderImage(page, scale: -1))
        XCTAssertNil(ComicPageRenderer.renderImage(page, scale: .nan))
        XCTAssertNil(ComicPageRenderer.renderImage(page, scale: .infinity))
        XCTAssertNil(ComicPageRenderer.renderImage(RenderablePage(pageSize: .zero, panels: []), scale: 1))
        XCTAssertNotNil(ComicPageRenderer.renderImage(page, scale: 1))
    }

    func testRendersOffMainThread() async throws {
        let page = Self.uprightTestPage()
        let image = await Task.detached { ComicPageRenderer.renderImage(page, scale: 1) }.value
        XCTAssertNotNil(image)
    }

    // MARK: - Orientation (bitmap and PDF must agree: WYSIWYG)

    /// 100×100 page, one panel with a white image, a caption over its centre containing "T".
    /// Caption frame in page points: (20, 20, 60, 60). Captions letter in the regular weight.
    private static func uprightTestPage() -> RenderablePage {
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let balloon = RenderableBalloon(kind: .caption, text: "T",
                                        frame: CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6),
                                        tail: CGPoint(x: 0.5, y: 0.5))
        let panel = RenderablePanel(slot: CGRect(x: 0, y: 0, width: 100, height: 100), image: ctx.makeImage()!,
                                    cropZoom: 1, cropOffset: .zero, balloons: [balloon])
        return RenderablePage(pageSize: CGSize(width: 100, height: 100), panels: [panel])
    }

    /// Dark-pixel counts in the top and bottom halves of the caption's interior (page points
    /// 25…75 on both axes, clear of the caption stroke), for an image rendered at `scale`.
    /// Uses the same top-left-origin owned-buffer convention as `pixel(_:x:y:)`.
    private func inkTopBottom(_ image: CGImage, scale: Int) -> (top: Int, bottom: Int) {
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var top = 0, bottom = 0
        for y in (25 * scale)..<(75 * scale) {
            for x in (25 * scale)..<(75 * scale) {
                let i = (y * w + x) * 4
                guard Int(data[i]) + Int(data[i + 1]) + Int(data[i + 2]) < 3 * 100 else { continue }
                if y < 50 * scale { top += 1 } else { bottom += 1 }
            }
        }
        return (top, bottom)
    }

    func testTextIsUprightInBitmap() throws {
        let img = try XCTUnwrap(ComicPageRenderer.renderImage(Self.uprightTestPage(), scale: 4))
        let ink = inkTopBottom(img, scale: 4)
        XCTAssertGreaterThan(ink.top + ink.bottom, 50, "the T should have been drawn")
        XCTAssertGreaterThan(ink.top, ink.bottom, "upright T has its bar (more ink) in the top half")
    }

    func testPDFMatchesBitmapOrientation() throws {
        let page = Self.uprightTestPage()
        let pdfData = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: page.pageSize)
        let consumer = try XCTUnwrap(CGDataConsumer(data: pdfData as CFMutableData))
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        pdf.beginPDFPage(nil)
        ComicPageRenderer.draw(page, in: pdf)
        pdf.endPDFPage()
        pdf.closePDF()

        let provider = try XCTUnwrap(CGDataProvider(data: pdfData as CFData))
        let doc = try XCTUnwrap(CGPDFDocument(provider))
        let pdfPage = try XCTUnwrap(doc.page(at: 1))
        let scale = 4
        let raster = try XCTUnwrap(CGContext(data: nil, width: 100 * scale, height: 100 * scale,
                                             bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        raster.setFillColor(CGColor(gray: 1, alpha: 1))
        raster.fill(CGRect(x: 0, y: 0, width: 100 * scale, height: 100 * scale))
        raster.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        raster.drawPDFPage(pdfPage)
        let img = try XCTUnwrap(raster.makeImage())

        let ink = inkTopBottom(img, scale: scale)
        XCTAssertGreaterThan(ink.top + ink.bottom, 50, "the T should have been drawn")
        XCTAssertGreaterThan(ink.top, ink.bottom, "PDF T must be upright, like the bitmap")
    }


}
