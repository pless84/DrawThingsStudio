//
//  ComicPageRenderer.swift
//  DrawThingsStudio
//
//  One CoreGraphics renderer for comic pages: panel images (aspect-fill + crop) and lettering
//  (speech balloons, thought clouds, shout bursts, caption boxes). Used by both the on-screen
//  preview and PDF/CBZ export so what you see is what you export.
//

import AppKit
import CoreGraphics
import CoreText

/// A panel ready to draw. `slot` is in page points, top-left-origin page coordinates
/// (margins/gutters already applied — see `ComicTemplates.pageRects`).
struct RenderablePanel {
    let slot: CGRect
    let image: CGImage?
    /// ≥ 1 (values below 1 are treated as 1).
    let cropZoom: Double
    /// Normalized −1…1 per axis, top-left convention (+x moves the image right, +y moves it down).
    /// ±1 moves the image so its edge meets the slot edge on that axis.
    let cropOffset: CGPoint
    let balloons: [RenderableBalloon]
}

/// A balloon. `frame` and `tail` are normalized 0…1 within the panel, top-left origin.
struct RenderableBalloon {
    let kind: BalloonKind
    let text: String
    let frame: CGRect
    let tail: CGPoint
}

struct RenderablePage {
    /// Page size in points.
    let pageSize: CGSize
    let panels: [RenderablePanel]
}

enum ComicPageRenderer {

    // MARK: - Constants

    static let panelBorderWidth: CGFloat = 1.5
    static let balloonStrokeWidth: CGFloat = 1.2
    static let maxBalloonHeightFraction: CGFloat = 0.6
    static let captionFill = CGColor(srgbRed: 1.0, green: 0.97, blue: 0.8, alpha: 1)
    static let placeholderGray: CGFloat = 0.85

    // MARK: - Page size

    /// Page size in points (inches × 72). Derived from `PanelSizing.pageInches` (ruling R1).
    static func pageSize(for project: StoryProject) -> CGSize {
        let inches = PanelSizing.pageInches(for: project)
        return CGSize(width: inches.width * 72, height: inches.height * 72)
    }

    // MARK: - Rendering

    /// Renders into a new sRGB RGBA8 bitmap of `pageSize × scale` pixels.
    static func renderImage(_ page: RenderablePage, scale: CGFloat) -> CGImage {
        let width = max(1, Int((page.pageSize.width * scale).rounded(.up)))
        let height = max(1, Int((page.pageSize.height * scale).rounded(.up)))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            preconditionFailure("ComicPageRenderer: could not create \(width)×\(height) bitmap context")
        }
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        draw(page, in: ctx)
        guard let image = ctx.makeImage() else {
            preconditionFailure("ComicPageRenderer: could not make image from bitmap context")
        }
        return image
    }

    /// Draws the page. `ctx` is sized `page.pageSize` in points with CG's bottom-left origin
    /// (bitmap or PDF context). The renderer flips once so all drawing below uses top-left
    /// page coordinates; images and CoreText are un-flipped locally so they are not mirrored.
    static func draw(_ page: RenderablePage, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: 0, y: page.pageSize.height)
        ctx.scaleBy(x: 1, y: -1)

        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: page.pageSize))

        for panel in page.panels {
            drawPanelContent(panel, in: ctx)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
            ctx.setLineWidth(panelBorderWidth)
            ctx.stroke(panel.slot)
            for balloon in panel.balloons {
                drawBalloon(balloon, slot: panel.slot, in: ctx)
            }
        }
    }

    // MARK: - Panel content

    private static func drawPanelContent(_ panel: RenderablePanel, in ctx: CGContext) {
        let slot = panel.slot
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: slot)

        guard let image = panel.image, image.width > 0, image.height > 0 else {
            ctx.setFillColor(CGColor(gray: placeholderGray, alpha: 1))
            ctx.fill(slot)
            drawText("Missing image", in: slot, font: NSFont.systemFont(ofSize: 10),
                     color: CGColor(gray: 0.5, alpha: 1), in: ctx)
            return
        }
        drawUpright(image, in: imageRect(imageSize: CGSize(width: image.width, height: image.height),
                                          slot: slot, zoom: panel.cropZoom, offset: panel.cropOffset),
                    ctx: ctx)
    }

    /// Aspect-fill, then zoom (≥ 1), then offset (−1…1; ±1 aligns the image edge with the slot edge).
    static func imageRect(imageSize: CGSize, slot: CGRect, zoom: Double, offset: CGPoint) -> CGRect {
        let fill = max(slot.width / imageSize.width, slot.height / imageSize.height)
        let s = fill * CGFloat(max(1, zoom))
        let w = imageSize.width * s, h = imageSize.height * s
        let ox = min(1, max(-1, offset.x)), oy = min(1, max(-1, offset.y))
        let x = slot.midX - w / 2 + ox * (w - slot.width) / 2
        let y = slot.midY - h / 2 + oy * (h - slot.height) / 2
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// `CGContext.draw(_:in:)` assumes a bottom-left origin; undo our flip around `rect`.
    private static func drawUpright(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: rect.minY + rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: rect)
        ctx.restoreGState()
    }

    // MARK: - Balloons

    /// Normalized frame actually used for drawing: fitted for text, then clamped inside the panel.
    static func layoutFrame(_ b: RenderableBalloon, panelSize: CGSize) -> CGRect {
        var f = balloonFrameFitting(b, panelSize: panelSize)
        f.size.width = min(max(f.width, 0.01), 1)
        if f.height > 1 { f.size.height = maxBalloonHeightFraction }
        f.size.height = max(f.height, 0.01)
        f.origin.x = min(max(f.minX, 0), 1 - f.width)
        f.origin.y = min(max(f.minY, 0), 1 - f.height)
        return f
    }

    /// Grows the balloon's height (width unchanged, top edge fixed) when the text does not fit
    /// even at the minimum font size, up to `maxBalloonHeightFraction` of the panel height.
    /// Returns a normalized frame; returns `b.frame` unchanged when the text already fits.
    static func balloonFrameFitting(_ b: RenderableBalloon, panelSize: CGSize) -> CGRect {
        let text = b.text.uppercased()
        let bold = b.kind == .shout
        func fits(_ h: CGFloat) -> Bool {
            let size = textRect(for: b.kind, in: CGRect(x: 0, y: 0, width: b.frame.width * panelSize.width,
                                                        height: h * panelSize.height)).size
            return textFits(text, fontSize: minFontSize, bold: bold, in: size)
        }
        guard !text.isEmpty, panelSize.height > 0, !fits(b.frame.height) else { return b.frame }
        guard b.frame.height < maxBalloonHeightFraction else { return b.frame }

        var h = b.frame.height
        let step = max(0.005, 1 / panelSize.height)   // ≈ 1pt or 0.5 % of the panel
        while h < maxBalloonHeightFraction {
            h = min(maxBalloonHeightFraction, h + step)
            if fits(h) { break }
        }
        var f = b.frame
        f.size.height = h
        return f
    }

    private static func drawBalloon(_ b: RenderableBalloon, slot: CGRect, in ctx: CGContext) {
        let n = layoutFrame(b, panelSize: slot.size)
        let frame = CGRect(x: slot.minX + n.minX * slot.width, y: slot.minY + n.minY * slot.height,
                           width: n.width * slot.width, height: n.height * slot.height)
        let tailPoint = CGPoint(x: slot.minX + b.tail.x * slot.width, y: slot.minY + b.tail.y * slot.height)
        let drawTail = !n.contains(b.tail)

        let path: CGPath
        switch b.kind {
        case .speech:
            let ellipse = CGPath(ellipseIn: frame, transform: nil)
            path = drawTail ? ellipse.union(wedgeTail(frame: frame, to: tailPoint)) : ellipse
        case .shout:
            let burst = burstPath(frame: frame)
            path = drawTail ? burst.union(wedgeTail(frame: frame, to: tailPoint, baseScale: 0.75)) : burst
        case .thought:
            path = cloudPath(frame: frame)
        case .caption:
            path = CGPath(rect: frame, transform: nil)   // captions carry no tail
        }

        ctx.saveGState()
        ctx.setFillColor(b.kind == .caption ? captionFill : CGColor(gray: 1, alpha: 1))
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
        ctx.setLineWidth(balloonStrokeWidth)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.drawPath(using: .fillStroke)
        if b.kind == .thought && drawTail {
            for circle in thoughtTailCircles(frame: frame, to: tailPoint) {
                ctx.addEllipse(in: circle)
                ctx.drawPath(using: .fillStroke)
            }
        }
        ctx.restoreGState()

        let text = b.text.uppercased()
        guard !text.isEmpty else { return }
        let rect = textRect(for: b.kind, in: frame)
        let bold = b.kind == .shout
        let size = fit(text, in: rect.size, max: maxFontSize, min: minFontSize, bold: bold)
        drawText(text, in: rect, font: letteringFont(size: size, bold: bold),
                 color: CGColor(gray: 0, alpha: 1), in: ctx)
    }

    /// Point on the ellipse inscribed in `frame` at angle `t`.
    private static func ellipsePoint(_ frame: CGRect, _ t: CGFloat, scale: CGFloat = 1) -> CGPoint {
        CGPoint(x: frame.midX + cos(t) * frame.width / 2 * scale,
                y: frame.midY + sin(t) * frame.height / 2 * scale)
    }

    /// Angle (in ellipse parameter space) of the direction from the balloon centre to `p`.
    private static func angle(from frame: CGRect, to p: CGPoint) -> CGFloat {
        atan2((p.y - frame.midY) / max(frame.height, 1), (p.x - frame.midX) / max(frame.width, 1))
    }

    /// Triangular tail whose base sits on the balloon edge nearest the tail point.
    private static func wedgeTail(frame: CGRect, to tip: CGPoint, baseScale: CGFloat = 0.9) -> CGPath {
        let t = angle(from: frame, to: tip)
        let spread: CGFloat = 0.22
        let path = CGMutablePath()
        // Base points slightly inside the edge (inside the burst's valleys for shouts) so the union closes cleanly.
        path.move(to: ellipsePoint(frame, t - spread, scale: baseScale))
        path.addLine(to: tip)
        path.addLine(to: ellipsePoint(frame, t + spread, scale: baseScale))
        path.closeSubpath()
        return path
    }

    /// Shout: 16-point jagged polygon, alternating radius 1.0 / 0.85.
    private static func burstPath(frame: CGRect) -> CGPath {
        let path = CGMutablePath()
        let count = 16
        for i in 0..<count {
            let t = CGFloat(i) / CGFloat(count) * 2 * .pi - .pi / 2
            let p = ellipsePoint(frame, t, scale: i.isMultiple(of: 2) ? 1.0 : 0.85)
            i == 0 ? path.move(to: p) : path.addLine(to: p)
        }
        path.closeSubpath()
        return path
    }

    /// Thought: ellipse with a scalloped edge made of 10 bumps.
    private static func cloudPath(frame: CGRect) -> CGPath {
        let bumps = 10
        let inner = frame.insetBy(dx: frame.width * 0.08, dy: frame.height * 0.08)
        var path: CGPath = CGPath(ellipseIn: inner, transform: nil)
        for i in 0..<bumps {
            let t = CGFloat(i) / CGFloat(bumps) * 2 * .pi
            let c = ellipsePoint(inner, t)
            let next = ellipsePoint(inner, t + 2 * .pi / CGFloat(bumps))
            let r = hypot(next.x - c.x, next.y - c.y) * 0.6
            path = path.union(CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r),
                                     transform: nil))
        }
        return path
    }

    /// Thought tail: 3 shrinking circles from the balloon edge toward the tail point.
    private static func thoughtTailCircles(frame: CGRect, to tip: CGPoint) -> [CGRect] {
        let start = ellipsePoint(frame, angle(from: frame, to: tip))
        let base = max(3, min(frame.width, frame.height) * 0.09)
        return (1...3).map { i in
            let f = CGFloat(i) / 3
            let c = CGPoint(x: start.x + (tip.x - start.x) * f, y: start.y + (tip.y - start.y) * f)
            let r = base * (1 - 0.28 * CGFloat(i - 1))
            return CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
        }
    }

    // MARK: - Lettering

    static let maxFontSize: CGFloat = 14
    static let minFontSize: CGFloat = 7

    /// Text area for a balloon frame: 12 % inset on each side for round shapes, 6 % for captions.
    static func textRect(for kind: BalloonKind, in frame: CGRect) -> CGRect {
        let inset: CGFloat = kind == .caption ? 0.06 : 0.12
        return frame.insetBy(dx: frame.width * inset, dy: frame.height * inset)
    }

    /// Largest size (stepping down 0.5 pt from `max`) at which the uppercased text fits `size`;
    /// `min` when nothing fits.
    static func fittedFontSize(text: String, in size: CGSize, max: CGFloat = 14, min: CGFloat = 7) -> CGFloat {
        fit(text.uppercased(), in: size, max: max, min: min, bold: false)
    }

    private static func fit(_ text: String, in size: CGSize, max: CGFloat, min: CGFloat, bold: Bool) -> CGFloat {
        var s = max
        while s > min {
            if textFits(text, fontSize: s, bold: bold, in: size) { return s }
            s -= 0.5
        }
        return min
    }

    private static func textFits(_ text: String, fontSize: CGFloat, bold: Bool, in size: CGSize) -> Bool {
        guard size.width > 0, size.height > 0 else { return false }
        let setter = CTFramesetterCreateWithAttributedString(
            attributed(text, font: letteringFont(size: fontSize, bold: bold), color: CGColor(gray: 0, alpha: 1)))
        var fitRange = CFRange()
        let needed = CTFramesetterSuggestFrameSizeWithConstraints(
            setter, CFRange(location: 0, length: 0), nil,
            CGSize(width: size.width, height: .greatestFiniteMagnitude), &fitRange)
        return needed.height <= size.height && needed.width <= size.width + 0.5
    }

    /// "Comic Sans MS" when installed, otherwise the system font (bold for shouts).
    static func letteringFont(size: CGFloat, bold: Bool) -> NSFont {
        if bold {
            return NSFont(name: "ComicSansMS-Bold", size: size)
                ?? NSFont(name: "Comic Sans MS Bold", size: size)
                ?? NSFont.boldSystemFont(ofSize: size)
        }
        return NSFont(name: "Comic Sans MS", size: size) ?? NSFont.systemFont(ofSize: size)
    }

    private static func attributed(_ text: String, font: NSFont, color: CGColor) -> CFAttributedString {
        var alignment = CTTextAlignment.center
        let paragraph = withUnsafeBytes(of: &alignment) { buf in
            var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size,
                                                  value: buf.baseAddress!)
            return CTParagraphStyleCreate(&setting, 1)
        }
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
        ]
        return NSAttributedString(string: text, attributes: attrs) as CFAttributedString
    }

    /// Draws text centred horizontally and vertically in `rect` (top-left page coordinates).
    private static func drawText(_ text: String, in rect: CGRect, font: NSFont, color: CGColor, in ctx: CGContext) {
        let setter = CTFramesetterCreateWithAttributedString(attributed(text, font: font, color: color))
        let needed = CTFramesetterSuggestFrameSizeWithConstraints(
            setter, CFRange(location: 0, length: 0), nil,
            CGSize(width: rect.width, height: .greatestFiniteMagnitude), nil)
        let h = min(rect.height, ceil(needed.height) + 1)
        let box = CGRect(x: rect.minX, y: rect.midY - h / 2, width: rect.width, height: h)

        ctx.saveGState()
        // Un-flip locally around `box` (symmetric, so the box keeps its numbers) for CoreText.
        ctx.translateBy(x: 0, y: box.minY + box.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0),
                                             CGPath(rect: box, transform: nil), nil)
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }
}
