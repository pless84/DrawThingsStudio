import Foundation
import CoreGraphics

/// A page template: panel slots normalized 0…1 within the page's LIVE area
/// (page minus margins), top-left origin, in LTR reading order
/// (rows top-to-bottom, left-to-right within a row). Gutters are already subtracted.
struct ComicTemplate: Identifiable {
    let id: String
    let name: String
    let slots: [CGRect]
}

enum ComicTemplates {
    /// Fractions of page width.
    static let gutter: CGFloat = 0.015
    static let margin: CGFloat = 0.05

    /// Gutter conversion into normalized live-area units.
    /// Live width = (1 − 2·margin)·W, so horizontal gutter = gutter / (1 − 2·margin).
    /// Live height depends on page aspect; templates are static, so the vertical gutter is
    /// computed for the reference page (US comic 10.25/6.625 ≈ 1.547 height/width):
    /// live height = (1.547 − 2·margin)·W, so vertical gutter = gutter / (1.547 − 2·margin).
    /// The physical gutter is therefore ~0.015·W on both axes for the default page and
    /// within a few percent for A4.
    private static let gx: CGFloat = gutter / (1 - 2 * margin)
    private static let gy: CGFloat = gutter / (10.25 / 6.625 - 2 * margin)

    /// Builds slots from rows of (height weight, column count). Row heights share the
    /// vertical space left after gutters; columns split evenly after gutters.
    private static func build(_ rows: [(weight: CGFloat, cols: Int)]) -> [CGRect] {
        let totalWeight = rows.reduce(0) { $0 + $1.weight }
        let availH = 1 - gy * CGFloat(rows.count - 1)
        var y: CGFloat = 0
        var out: [CGRect] = []
        for row in rows {
            let h = availH * row.weight / totalWeight
            let w = (1 - gx * CGFloat(row.cols - 1)) / CGFloat(row.cols)
            for c in 0..<row.cols {
                out.append(CGRect(x: CGFloat(c) * (w + gx), y: y, width: w, height: h))
            }
            y += h + gy
        }
        return out
    }

    static let all: [ComicTemplate] = [
        ComicTemplate(id: "splash", name: "Splash", slots: build([(1, 1)])),
        ComicTemplate(id: "stack2", name: "Two Rows", slots: build([(1, 1), (1, 1)])),
        ComicTemplate(id: "rows3", name: "Three Rows", slots: build([(1, 1), (1, 1), (1, 1)])),
        ComicTemplate(id: "grid2x2", name: "Grid 2×2", slots: build([(1, 2), (1, 2)])),
        ComicTemplate(id: "grid2x3", name: "Grid 2×3", slots: build([(1, 2), (1, 2), (1, 2)])),
        ComicTemplate(id: "bigTop2", name: "Big Top + 2", slots: build([(0.55, 1), (0.45, 2)])),
        ComicTemplate(id: "wide1grid2x2", name: "Wide Top + Grid", slots: build([(0.25, 1), (0.375, 2), (0.375, 2)]))
    ]

    static func template(id: String) -> ComicTemplate {
        all.first { $0.id == id } ?? all.first { $0.id == "grid2x2" }!
    }

    /// Normalized slots, mirrored horizontally when rtl. Slot order stays reading order.
    static func slots(for t: ComicTemplate, rtl: Bool) -> [CGRect] {
        guard rtl else { return t.slots }
        return t.slots.map { CGRect(x: 1 - $0.maxX, y: $0.minY, width: $0.width, height: $0.height) }
    }

    /// Slots converted to page points (top-left origin). Live area = page inset by
    /// margin × page width on all sides.
    static func pageRects(for template: ComicTemplate, pageSize: CGSize, rtl: Bool) -> [CGRect] {
        let m = margin * pageSize.width
        let live = CGRect(x: m, y: m, width: pageSize.width - 2 * m, height: pageSize.height - 2 * m)
        return slots(for: template, rtl: rtl).map {
            CGRect(x: live.minX + $0.minX * live.width,
                   y: live.minY + $0.minY * live.height,
                   width: $0.width * live.width,
                   height: $0.height * live.height)
        }
    }
}
