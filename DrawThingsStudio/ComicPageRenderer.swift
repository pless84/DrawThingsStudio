//
//  ComicPageRenderer.swift
//  DrawThingsStudio
//
//  One CoreGraphics renderer for comic pages: panel images (aspect-fill + crop) and lettering
//  (speech balloons, thought clouds, shout bursts, caption boxes). Used by both the on-screen
//  preview and PDF/CBZ export so what you see is what you export.
//
//  Everything here is `nonisolated` (the target defaults to MainActor isolation) so export can
//  render pages off the main thread. Only `pageSize(for: StoryProject)` touches SwiftData and
//  stays on the MainActor. Fonts are CTFonts (thread-safe), not NSFonts.
//

import CoreGraphics
import CoreText
import Foundation

/// A panel ready to draw. `slot` is in page points, top-left-origin page coordinates
/// (margins/gutters already applied — see `ComicTemplates.pageRects`).
nonisolated struct RenderablePanel: Sendable {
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
nonisolated struct RenderableBalloon: Sendable {
    let kind: BalloonKind
    let text: String
    let frame: CGRect
    let tail: CGPoint
}

nonisolated struct RenderablePage: Sendable {
    /// Page size in points.
    let pageSize: CGSize
    let panels: [RenderablePanel]
}

nonisolated enum ComicPageRenderer {

    // MARK: - Constants

    static let panelBorderWidth: CGFloat = 1.5
    static let balloonStrokeWidth: CGFloat = 1.2
    static let maxBalloonHeightFraction: CGFloat = 0.6
    static let maxFontSize: CGFloat = 14
    static let minFontSize: CGFloat = 7
    static let placeholderGray: CGFloat = 0.85
    static var captionFill: CGColor { CGColor(srgbRed: 1.0, green: 0.97, blue: 0.8, alpha: 1) }

    // MARK: - Page size

    /// Page size in points (inches × 72). Derived from `PanelSizing.pageInches` (ruling R1).
    @MainActor
    static func pageSize(for project: StoryProject) -> CGSize {
        pageSize(inches: PanelSizing.pageInches(for: project))
    }

    static func pageSize(inches: CGSize) -> CGSize {
        CGSize(width: inches.width * 72, height: inches.height * 72)
    }

    // MARK: - Rendering

    /// Renders into a new sRGB RGBA8 bitmap of `pageSize × scale` pixels.
    /// Returns nil for a non-finite or non-positive scale/page size, or if CoreGraphics fails.
    static func renderImage(_ page: RenderablePage, scale: CGFloat) -> CGImage? {
        let pw = page.pageSize.width * scale, ph = page.pageSize.height * scale
        guard scale.isFinite, scale > 0, pw.isFinite, ph.isFinite, pw > 0, ph > 0,
              pw < CGFloat(Int32.max), ph < CGFloat(Int32.max),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = max(1, Int(pw.rounded(.up)))
        let height = max(1, Int(ph.rounded(.up)))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        draw(page, in: ctx)
        return ctx.makeImage()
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
            let tails = drawnTails(panel.balloons, panelSize: panel.slot.size)
            for (balloon, tail) in zip(panel.balloons, tails) {
                drawBalloon(balloon, tail: tail, slot: panel.slot, in: ctx)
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
            drawText("Missing image", in: slot, font: systemFont(size: 10, bold: false),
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

    private static func isBold(_ kind: BalloonKind) -> Bool {
        if case .shout = kind { return true }
        return false
    }

    private static func isCaption(_ kind: BalloonKind) -> Bool {
        if case .caption = kind { return true }
        return false
    }

    /// Normalized frame actually used for drawing: fitted for text, then clamped inside the panel.
    ///
    /// Note: `balloonFrameFitting` measures the text at the frame's *input* width; the width is
    /// clamped to ≤ 1 (and the frame shifted) only afterwards. An input wider than the panel is
    /// therefore measured wider than it is drawn, and its text may need the minimum font / clip.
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
    /// Returns a normalized frame; returns `b.frame` unchanged when the text already fits or the
    /// frame is already at least the maximum height. Uses a binary search for the smallest
    /// height that fits (to within ~0.25 pt); returns the maximum when even that does not fit.
    static func balloonFrameFitting(_ b: RenderableBalloon, panelSize: CGSize) -> CGRect {
        let text = b.text.uppercased()
        let bold = isBold(b.kind)
        func fits(_ h: CGFloat) -> Bool {
            let size = textRect(for: b.kind, in: CGRect(x: 0, y: 0, width: b.frame.width * panelSize.width,
                                                        height: h * panelSize.height)).size
            return textFits(text, fontSize: minFontSize, bold: bold, in: size)
        }
        guard !text.isEmpty, panelSize.height > 0, panelSize.width > 0,
              b.frame.height < maxBalloonHeightFraction, !fits(b.frame.height) else { return b.frame }

        var f = b.frame
        guard fits(maxBalloonHeightFraction) else {
            f.size.height = maxBalloonHeightFraction
            return f
        }
        var lo = b.frame.height                // does not fit
        var hi = maxBalloonHeightFraction      // fits
        let tolerance = 0.25 / panelSize.height
        while hi - lo > tolerance {
            let mid = (lo + hi) / 2
            if fits(mid) { hi = mid } else { lo = mid }
        }
        f.size.height = hi
        return f
    }

    /// Normalized tail tips as drawn for a panel's balloons (in draw order), nil for no tail.
    ///
    /// A tail inside the balloon's stored `frame` is hidden (the editor stores the drawn frame when
    /// a user drags a tail into it). A tail outside the stored frame that ends inside the drawn
    /// frame (`layoutFrame`) only because the renderer grew the balloon for its text moves to just
    /// outside the grown balloon on the side it was on: above it for a tail that pointed up (a
    /// balloon near the panel bottom grows upward), else below it.
    /// If a balloon drawn later (on top) would cover the moved tip, the tip stops halfway to that
    /// balloon, or the tail is dropped when there is no room.
    ///
    /// A stored tail is first pulled just inside the panel (`clampedTip`), so a tail stored on or
    /// past the border is drawn at the edge. Any tail drawn outside its balloon needs room: its tip
    /// strictly inside the panel (off the borders), and the tail as drawn (`tailIsClear`) inside
    /// the panel and clear of the outlines of the balloons drawn later (on top). Without room it is
    /// left out; it comes back once there is room.
    static func drawnTails(_ balloons: [RenderableBalloon], panelSize: CGSize) -> [CGPoint?] {
        let layouts = balloons.map { layoutFrame($0, panelSize: panelSize) }
        func hasRoom(_ i: Int, _ tip: CGPoint) -> Bool {
            tip.x > 0 && tip.x < 1 && tip.y > 0 && tip.y < 1
                && tailIsClear(balloons[i].kind, frame: layouts[i], tip: tip,
                               others: balloons.indices.dropFirst(i + 1).map { (balloons[$0].kind, layouts[$0]) },
                               panelSize: panelSize)
        }
        return balloons.indices.map { i -> CGPoint? in
            let b = balloons[i], n = layouts[i]
            var tail = clampedTip(b.tail, kind: b.kind, frame: n, panelSize: panelSize)
            guard n.contains(tail) else { return hasRoom(i, tail) ? tail : nil }
            guard !b.frame.contains(b.tail) else { return nil }
            let laterOnTip = layouts[(i + 1)...].filter { $0.minX <= tail.x && tail.x <= $0.maxX }
            if b.tail.y < b.frame.minY {
                // Pointed up (a balloon clamped at the panel bottom grows upward): stay above it.
                guard n.minY > 0 else { return nil }
                tail.y = n.minY - 0.03
                for later in laterOnTip where later.minY < n.minY && later.maxY > tail.y {
                    guard later.maxY < n.minY - 0.01 else { return nil }
                    tail.y = (later.maxY + n.minY) / 2
                }
            } else {
                guard n.maxY < 1 else { return nil }
                tail.y = n.maxY + 0.03
                for later in laterOnTip where later.maxY > n.maxY && later.minY < tail.y {
                    guard later.minY > n.maxY + 0.01 else { return nil }
                    tail.y = (n.maxY + later.minY) / 2
                }
            }
            return hasRoom(i, tail) ? tail : nil
        }
    }

    private static func drawBalloon(_ b: RenderableBalloon, tail: CGPoint?, slot: CGRect, in ctx: CGContext) {
        let n = layoutFrame(b, panelSize: slot.size)
        let frame = CGRect(x: slot.minX + n.minX * slot.width, y: slot.minY + n.minY * slot.height,
                           width: n.width * slot.width, height: n.height * slot.height)
        let drawTail = tail != nil
        let tailPoint = CGPoint(x: slot.minX + (tail?.x ?? 0) * slot.width, y: slot.minY + (tail?.y ?? 0) * slot.height)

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
        ctx.setFillColor(isCaption(b.kind) ? captionFill : CGColor(gray: 1, alpha: 1))
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
        ctx.setLineWidth(balloonStrokeWidth)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.drawPath(using: .fillStroke)
        if case .thought = b.kind, drawTail {
            for circle in thoughtTailCircles(frame: frame, to: tailPoint) {
                ctx.addEllipse(in: circle)
                ctx.drawPath(using: .fillStroke)
            }
        }
        ctx.restoreGState()

        let text = b.text.uppercased()
        guard !text.isEmpty else { return }
        let rect = textRect(for: b.kind, in: frame)
        let bold = isBold(b.kind)
        let size = fittedFontSize(text: text, in: rect.size, bold: bold)
        drawText(text, in: rect, font: letteringFont(size: size, bold: bold),
                 color: CGColor(gray: 0, alpha: 1), in: ctx)
    }

    /// Point on the ellipse inscribed in `frame` at angle `t`.
    private static func ellipsePoint(_ frame: CGRect, _ t: CGFloat, scale: CGFloat = 1) -> CGPoint {
        CGPoint(x: frame.midX + cos(t) * frame.width / 2 * scale,
                y: frame.midY + sin(t) * frame.height / 2 * scale)
    }

    /// Angle (in ellipse parameter space) of the direction from the balloon centre to `p`.
    /// Exact "nearest edge" for circles, a close approximation for ellipses.
    private static func angle(from frame: CGRect, to p: CGPoint) -> CGFloat {
        atan2((p.y - frame.midY) / max(frame.height, 1), (p.x - frame.midX) / max(frame.width, 1))
    }

    /// How far inside the panel border (normalized) a tail tip is kept.
    static let tipInset: CGFloat = 0.002

    /// `tip` pulled inside the panel: `tipInset` from the border, plus, for a thought balloon
    /// drawn in `frame`, the radius of its last tail circle (which is centred on the tip), so the
    /// tail drawn there fits. All normalized within a panel of `panelSize`.
    static func clampedTip(_ tip: CGPoint, kind: BalloonKind, frame: CGRect, panelSize: CGSize) -> CGPoint {
        let w = max(panelSize.width, 1), h = max(panelSize.height, 1)
        var r: CGFloat = 0
        if case .thought = kind {
            r = thoughtBubbleRadius(frame: CGRect(x: 0, y: 0, width: frame.width * w, height: frame.height * h), 3)
        }
        let mx = min(tipInset + r / w, 0.5), my = min(tipInset + r / h, 0.5)
        return CGPoint(x: min(max(tip.x, mx), 1 - mx), y: min(max(tip.y, my), 1 - my))
    }

    /// Whether a `kind` balloon's tail, drawn from `frame` to `tip`, stays inside the panel and
    /// overlaps none of the `others` balloons' outlines as drawn (all normalized within a panel of
    /// `panelSize`). Uses the shapes actually drawn: the wedge for speech and shout, the three
    /// circles for thought; the ellipse, burst, cloud or box of each other balloon.
    static func tailIsClear(_ kind: BalloonKind, frame: CGRect, tip: CGPoint,
                            others: [(kind: BalloonKind, frame: CGRect)], panelSize: CGSize) -> Bool {
        let w = max(panelSize.width, 1), h = max(panelSize.height, 1)
        func points(_ r: CGRect) -> CGRect { CGRect(x: r.minX * w, y: r.minY * h, width: r.width * w, height: r.height * h) }
        let f = points(frame), t = CGPoint(x: tip.x * w, y: tip.y * h)
        let tail: CGPath
        switch kind {
        case .caption: return true                       // captions carry no tail
        case .speech: tail = wedgeTail(frame: f, to: t)
        case .shout: tail = wedgeTail(frame: f, to: t, baseScale: 0.75)
        case .thought:
            let circles = CGMutablePath()
            thoughtTailCircles(frame: f, to: t).forEach { circles.addEllipse(in: $0) }
            tail = circles
        }
        guard CGRect(x: 0, y: 0, width: w, height: h).contains(tail.boundingBoxOfPath) else { return false }
        return !others.contains { tail.intersects(outline($0.kind, frame: points($0.frame))) }
    }

    /// A balloon's outline as drawn in `frame`, without its tail, for overlap tests: the cloud as
    /// one polygon around its bumps (`cloudHull`), so a test costs one simple path.
    private static func outline(_ kind: BalloonKind, frame: CGRect) -> CGPath {
        switch kind {
        case .speech: return CGPath(ellipseIn: frame, transform: nil)
        case .shout: return burstPath(frame: frame)
        case .caption: return CGPath(rect: frame, transform: nil)
        case .thought: return cloudHull(frame: frame)
        }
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

    /// Thought: a rounded body with a scalloped edge, drawn inside `frame`. The body and bumps are
    /// merged in one step (`normalized`), not one union per bump.
    private static func cloudPath(frame: CGRect) -> CGPath {
        let parts = cloudParts(frame: frame)
        guard !parts.bumps.isEmpty else { return parts.body }
        let path = CGMutablePath()
        path.addPath(parts.body)
        parts.bumps.forEach { path.addEllipse(in: $0) }
        return path.normalized()
    }

    /// Most bumps a cloud gets; a frame that would need more (a thin strip) gets bigger bumps
    /// spaced further apart instead.
    static let cloudBumpLimit = 160

    /// The cloud's bump radius r, and its body's edge as a closed polyline (first point repeated
    /// last) with the length run up to each point; nil for a frame drawn as a plain ellipse.
    /// The body is a superellipse (|x/A|^3.5 + |y/B|^3.5 = 1, A and B the half sides less r).
    /// r is a fifth of the frame's smaller side; a frame that would need more than
    /// `cloudBumpLimit` bumps at that size gets bumps big enough for `cloudBumpHeadroom` fewer
    /// than the limit, up to `cloudMaxBumpRadius` of the smaller side; one that would need more
    /// than that many even at the cap is too thin. Too small for bumps, or too thin, it is a plain
    /// ellipse.
    /// `count` is the number of bumps: `bumpCount`, or up to half as many again (within the
    /// limit) where that leaves part of the lettering area (`textRect`) outside the cloud, the
    /// first that covers it (`letteringIsCovered`); a frame no count covers is a plain ellipse too.
    /// Cached by frame size (`CloudCache`): the editor asks for the same clouds many times a
    /// frame, and a balloon being dragged keeps its size.
    private static func cloudGeometry(frame: CGRect) -> CloudGeometry? {
        cloudCache.geometry(for: frame) { makeCloudGeometry(frame: $0) }
    }

    typealias CloudGeometry = (r: CGFloat, points: [CGPoint], lengths: [CGFloat], count: Int)

    /// Bumps a thin strip's spacing leaves spare under `cloudBumpLimit`, so the lettering check can
    /// still add bumps there.
    static let cloudBumpHeadroom = cloudBumpLimit / 20

    /// Recently built clouds by frame size, built at the origin and moved to each frame on the way
    /// out; shared by the editor (main actor) and exports (background). When full, one entry
    /// makes way for each new one.
    private final class CloudCache: @unchecked Sendable {
        private struct Key: Hashable { let w, h: CGFloat }
        private let lock = NSLock()
        private var entries: [Key: CloudGeometry?] = [:]
        static let capacity = 256

        func geometry(for frame: CGRect, make: (CGRect) -> CloudGeometry?) -> CloudGeometry? {
            let key = Key(w: frame.width, h: frame.height)
            let cached: CloudGeometry?
            if let hit = lock.withLock({ entries[key] }) {
                cached = hit
            } else {
                cached = make(CGRect(origin: .zero, size: frame.size))
                lock.withLock {
                    if entries.count >= Self.capacity, let any = entries.keys.first { entries[any] = nil }
                    entries[key] = .some(cached)
                }
            }
            guard let g = cached else { return nil }
            let dx = frame.minX, dy = frame.minY
            guard dx != 0 || dy != 0 else { return g }
            return (g.r, g.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }, g.lengths, g.count)
        }
    }

    private static let cloudCache = CloudCache()

    private static func makeCloudGeometry(frame: CGRect) -> CloudGeometry? {
        guard let (r, points, lengths) = cloudBody(frame: frame) else { return nil }
        let first = bumpCount(lengths.last ?? 0, r)
        let last = max(first, min(cloudBumpLimit, Int((CGFloat(first) * 1.5).rounded(.up))))
        let body = CGMutablePath()
        body.addLines(between: Array(points.dropLast()))
        body.closeSubpath()
        let text = textRect(for: .thought, in: frame)
        for count in first...last {
            let centres = bumpCentres(points: points, lengths: lengths, count: count)
            if letteringIsCovered(text, body: body, bumps: centres, r: r, centre: CGPoint(x: frame.midX, y: frame.midY)) {
                return (r, points, lengths, count)
            }
        }
        return nil
    }

    /// The bump count a cloud in `frame` starts from, before the lettering check adds any; nil for
    /// a frame with no cloud body. For tests: the thin strips' headroom is under this count.
    static func cloudStartingBumpCount(frame: CGRect) -> Int? {
        cloudBody(frame: frame).map { bumpCount($0.lengths.last ?? 0, $0.r) }
    }

    /// The cloud's bump radius and its body's edge (see `cloudGeometry`), before the bumps are
    /// counted; nil for a frame too small or too thin for a cloud.
    private static func cloudBody(frame: CGRect) -> (r: CGFloat, points: [CGPoint], lengths: [CGFloat])? {
        func edge(_ r: CGFloat) -> (points: [CGPoint], lengths: [CGFloat])? {
            let a = frame.width / 2 - r, b = frame.height / 2 - r
            guard a > 0, b > 0 else { return nil }
            let e: CGFloat = 2 / 3.5, samples = 360
            let points = (0...samples).map { i -> CGPoint in
                let t = CGFloat(i) / CGFloat(samples) * 2 * .pi, c = cos(t), s = sin(t)
                return CGPoint(x: frame.midX + a * CGFloat(signOf: c, magnitudeOf: pow(abs(c), e)),
                               y: frame.midY + b * CGFloat(signOf: s, magnitudeOf: pow(abs(s), e)))
            }
            var lengths: [CGFloat] = [0]
            for i in 1...samples {
                lengths.append(lengths[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y))
            }
            return (points, lengths)
        }
        let side = min(frame.width, frame.height)
        var r = side * 0.2
        guard r >= 0.5, var e = edge(r) else { return nil }
        if bumpCount(e.lengths.last ?? 0, r) > cloudBumpLimit {
            r = min(0.6 * (e.lengths.last ?? 0) / CGFloat(cloudBumpLimit - cloudBumpHeadroom), side * cloudMaxBumpRadius)
            // Past the radius cap the count would climb back to the limit: keep the headroom.
            guard let wider = edge(r), bumpCount(wider.lengths.last ?? 0, r) <= cloudBumpLimit - cloudBumpHeadroom
            else { return nil }
            e = wider
        }
        return (r, e.points, e.lengths)
    }

    /// `count` points spaced evenly by length along the closed polyline `points` (with `lengths`
    /// run up to each), starting at its first point.
    private static func bumpCentres(points: [CGPoint], lengths: [CGFloat], count: Int) -> [CGPoint] {
        let samples = points.count - 1, perimeter = lengths[samples]
        var centres: [CGPoint] = []
        var j = 1
        for k in 0..<count {
            let target = perimeter * CGFloat(k) / CGFloat(count)
            while j < samples, lengths[j] < target { j += 1 }
            let span = max(lengths[j] - lengths[j - 1], .ulpOfOne)
            let f = min(max((target - lengths[j - 1]) / span, 0), 1)
            centres.append(CGPoint(x: points[j - 1].x + (points[j].x - points[j - 1].x) * f,
                                   y: points[j - 1].y + (points[j].y - points[j - 1].y) * f))
        }
        return centres
    }

    /// Whether the cloud (`body` and bumps of radius r at `bumps`, in order round the body)
    /// covers `text`. Its edge dips into the cloud only at the valleys, where neighbouring bumps
    /// meet, and the area's own corners: so it is covered when every pair of neighbours overlaps,
    /// every valley is outside `text`, and every corner of `text` is in the cloud.
    private static func letteringIsCovered(_ text: CGRect, body: CGPath, bumps: [CGPoint], r: CGFloat,
                                           centre: CGPoint) -> Bool {
        for (a, b) in zip(bumps, bumps.dropFirst() + bumps.prefix(1)) {
            let d = hypot(b.x - a.x, b.y - a.y)
            guard d < 2 * r, d > 0 else { return false }
            let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            var nx = (b.y - a.y) / d, ny = (a.x - b.x) / d
            if nx * (m.x - centre.x) + ny * (m.y - centre.y) < 0 { nx = -nx; ny = -ny }
            let rise = (r * r - d * d / 4).squareRoot()
            if text.contains(CGPoint(x: m.x + nx * rise, y: m.y + ny * rise)) { return false }
        }
        let corners = [CGPoint(x: text.minX, y: text.minY), CGPoint(x: text.maxX, y: text.minY),
                       CGPoint(x: text.minX, y: text.maxY), CGPoint(x: text.maxX, y: text.maxY)]
        return corners.allSatisfy { p in body.contains(p) || bumps.contains { hypot(p.x - $0.x, p.y - $0.y) <= r } }
    }

    /// Largest bump radius, as a share of the frame's smaller side. With bumps of radius k·side
    /// at most r / 0.6 apart, a valley sits k·√(1 − 1/1.2²) ≈ 0.553k beyond the body. The body's
    /// half height is (0.5 − k)·side at the middle but only about 0.908 of that at the text
    /// area's ends (0.35 of the width out, on the superellipse), so the valleys there are at
    /// least 0.908·(0.5 − k) + 0.553k from the centre: 0.351 sides at k = 0.29, still outside the
    /// text area (0.35, a 15 % inset). (`cloudGeometry` checks the lettering is covered anyway.)
    static let cloudMaxBumpRadius: CGFloat = 0.29

    /// Bumps of radius r along an edge of length `perimeter`: spaced at most r / 0.6 (so they
    /// overlap), at least 8.
    private static func bumpCount(_ perimeter: CGFloat, _ r: CGFloat) -> Int {
        max(8, Int((perimeter / (r / 0.6)).rounded(.up)))
    }

    /// The cloud's body and the circles of its bumps, all inside `frame` (see `cloudGeometry`):
    /// the bumps sit on the body's edge, fuller than an ellipse towards the frame's corners, and
    /// the scallops' valleys stay outside the text area (`textRect`, as for speech). They are
    /// spaced evenly along the edge (by length, not angle), close enough to overlap, at least 8
    /// and at most `cloudBumpLimit`. A frame with no cloud gets a plain ellipse and no bumps.
    static func cloudParts(frame: CGRect) -> (body: CGPath, bumps: [CGRect]) {
        guard let (r, points, lengths, count) = cloudGeometry(frame: frame) else {
            return (CGPath(ellipseIn: frame, transform: nil), [])
        }
        let bumps = bumpCentres(points: points, lengths: lengths, count: count).map {
            CGRect(x: $0.x - r, y: $0.y - r, width: 2 * r, height: 2 * r)
        }
        let body = CGMutablePath()
        body.addLines(between: Array(points.dropLast()))
        body.closeSubpath()
        return (body, bumps)
    }

    /// One polygon around the whole cloud: the body's edge pushed out by r (the bumps' outer
    /// envelope; the body is convex). For a plain-ellipse cloud, the ellipse.
    static func cloudHull(frame: CGRect) -> CGPath {
        guard let hull = cloudHullPoints(frame: frame) else { return CGPath(ellipseIn: frame, transform: nil) }
        let path = CGMutablePath()
        path.addLines(between: hull)
        path.closeSubpath()
        return path
    }

    /// The vertices of `cloudHull`; nil for a plain-ellipse cloud.
    private static func cloudHullPoints(frame: CGRect) -> [CGPoint]? {
        guard let (r, points, _, _) = cloudGeometry(frame: frame) else { return nil }
        let n = points.count - 1
        return (0..<n).map { i -> CGPoint in
            let prev = points[(i + n - 1) % n], next = points[(i + 1) % n], p = points[i]
            var nx = next.y - prev.y, ny = prev.x - next.x
            let len = max(hypot(nx, ny), .ulpOfOne)
            nx /= len; ny /= len
            if nx * (p.x - frame.midX) + ny * (p.y - frame.midY) < 0 { nx = -nx; ny = -ny }
            return CGPoint(x: p.x + r * nx, y: p.y + r * ny)
        }
    }

    /// Where a thought tail leaves the cloud toward `tip`: where the ray from the frame's centre
    /// crosses `cloudHull` (the bumps' outer reach in that direction, not just along the body's
    /// normal). The inscribed ellipse for a plain cloud.
    private static func cloudEdge(frame: CGRect, toward tip: CGPoint) -> CGPoint {
        let dx = tip.x - frame.midX, dy = tip.y - frame.midY
        guard hypot(dx, dy) > 0, let hull = cloudHullPoints(frame: frame) else {
            return ellipsePoint(frame, angle(from: frame, to: tip))
        }
        // Largest t with centre + t·(dx, dy) on a hull edge p + s·(q − p), 0 ≤ s ≤ 1.
        var best: CGFloat = 0
        for (p, q) in zip(hull, hull.dropFirst() + hull.prefix(1)) {
            let ex = q.x - p.x, ey = q.y - p.y
            let den = dx * ey - dy * ex
            guard abs(den) > .ulpOfOne else { continue }
            let px = p.x - frame.midX, py = p.y - frame.midY
            let t = (px * ey - py * ex) / den, sOn = (px * dy - py * dx) / den
            if sOn >= -1e-9, sOn <= 1 + 1e-9, t > best { best = t }
        }
        return CGPoint(x: frame.midX + dx * best, y: frame.midY + dy * best)
    }

    /// Thought tail: 3 shrinking circles from the cloud's edge toward the tail point.
    static func thoughtTailCircles(frame: CGRect, to tip: CGPoint) -> [CGRect] {
        let start = cloudEdge(frame: frame, toward: tip)
        return (1...3).map { i in
            let f = CGFloat(i) / 3
            let c = CGPoint(x: start.x + (tip.x - start.x) * f, y: start.y + (tip.y - start.y) * f)
            let r = thoughtBubbleRadius(frame: frame, i)
            return CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
        }
    }

    /// Radius of a thought tail's i-th bubble (1 to 3, shrinking toward the tip).
    private static func thoughtBubbleRadius(frame: CGRect, _ i: Int) -> CGFloat {
        max(3, min(frame.width, frame.height) * 0.09) * (1 - 0.28 * CGFloat(i - 1))
    }

    // MARK: - Lettering

    /// Text area for a balloon frame: 15 % inset on each side for round shapes (speech, thought,
    /// shout — keeps the rect inside the ellipse and the cloud's valleys), 6 % for captions.
    static func textRect(for kind: BalloonKind, in frame: CGRect) -> CGRect {
        let inset: CGFloat = isCaption(kind) ? 0.06 : 0.15
        return frame.insetBy(dx: frame.width * inset, dy: frame.height * inset)
    }

    /// Largest size (stepping down 0.5 pt from `max`) at which the uppercased text fits `size`
    /// (the text area, already inset); `min` when nothing fits. `bold` selects the shout face.
    static func fittedFontSize(text: String, in size: CGSize, max: CGFloat = 14, min: CGFloat = 7,
                               bold: Bool = false) -> CGFloat {
        let upper = text.uppercased()
        var s = max
        while s > min {
            if textFits(upper, fontSize: s, bold: bold, in: size) { return s }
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
    static func letteringFont(size: CGFloat, bold: Bool) -> CTFont {
        let comic = CTFontCreateWithName("Comic Sans MS" as CFString, size, nil)
        // CTFontCreateWithName silently substitutes a fallback when the font is missing.
        guard (CTFontCopyFamilyName(comic) as String) == "Comic Sans MS" else {
            return systemFont(size: size, bold: bold)
        }
        guard bold else { return comic }
        return CTFontCreateCopyWithSymbolicTraits(comic, size, nil, .traitBold, .traitBold)
            ?? systemFont(size: size, bold: true)
    }

    private static func systemFont(size: CGFloat, bold: Bool) -> CTFont {
        CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
    }

    private static func attributed(_ text: String, font: CTFont, color: CGColor) -> CFAttributedString {
        var alignment = CTTextAlignment.center
        let paragraph = withUnsafeBytes(of: &alignment) { buf in
            var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size,
                                                  value: buf.baseAddress!)
            return CTParagraphStyleCreate(&setting, 1)
        }
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color,
            kCTParagraphStyleAttributeName: paragraph,
        ]
        return CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)
    }

    /// Draws text centred horizontally and vertically in `rect` (top-left page coordinates).
    private static func drawText(_ text: String, in rect: CGRect, font: CTFont, color: CGColor, in ctx: CGContext) {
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
