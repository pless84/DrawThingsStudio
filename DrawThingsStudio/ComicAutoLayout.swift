import Foundation
import CoreGraphics

struct LayoutInputPanel {
    let sceneId: UUID
    /// panelSizeHint: full/half/quarter/wide; nil = full.
    let hint: String?
    /// width / height of the generated image.
    let imageAspect: Double
}

struct PlannedPage: Equatable {
    let templateId: String
    let sceneIds: [UUID]
}

struct PlannedBalloon: Equatable {
    let kind: BalloonKind
    let text: String
    let speakerName: String?
    /// Normalized within the panel, top-left origin.
    let frame: CGRect
    var tail: CGPoint
}

enum ComicAutoLayout {
    private static let maxRun = 6
    private static let scoreTolerance = 0.05
    private static let cleanLoss = 0.25

    /// Fraction of the image area cut by aspect-fill into a slot.
    static func cropLoss(imageAspect: Double, slotAspect: Double) -> Double {
        let lo = min(imageAspect, slotAspect), hi = max(imageAspect, slotAspect)
        guard hi > 0 else { return 0 }
        return 1 - lo / hi
    }

    /// pageAspect = page width / page height. Slot aspect (width/height) in page units:
    /// (slot.w · liveW) / (slot.h · liveH) with liveW = (1 − 2m)·W and liveH = H − 2m·W.
    private static func slotAspect(_ slot: CGRect, pageAspect: Double) -> Double {
        let m = Double(ComicTemplates.margin)
        let liveW = 1 - 2 * m
        let liveH = 1 / pageAspect - 2 * m
        return (Double(slot.width) * liveW) / (Double(slot.height) * liveH)
    }

    static func planPages(_ panels: [LayoutInputPanel], pageAspect: Double) -> [PlannedPage] {
        var pages: [PlannedPage] = []
        var i = 0
        while i < panels.count {
            let p = panels[i]
            if isFull(p) {
                pages.append(PlannedPage(templateId: "splash", sceneIds: [p.sceneId]))
                i += 1
                continue
            }
            var run: [LayoutInputPanel] = []
            var j = i
            while j < panels.count, run.count < maxRun, !isFull(panels[j]) {
                run.append(panels[j]); j += 1
            }
            let choice = bestTemplate(for: run, pageAspect: pageAspect)
            pages.append(PlannedPage(templateId: choice.template.id,
                                     sceneIds: run.prefix(choice.k).map(\.sceneId)))
            i += choice.k
        }
        return pages
    }

    private static func isFull(_ p: LayoutInputPanel) -> Bool {
        p.hint == nil || p.hint == "full"
    }

    private struct Candidate { let template: ComicTemplate; let k: Int; let score: Double; let maxLoss: Double }

    private static func bestTemplate(for run: [LayoutInputPanel], pageAspect: Double) -> (template: ComicTemplate, k: Int) {
        var candidates: [Candidate] = []
        for k in stride(from: min(run.count, maxRun), through: 1, by: -1) {
            for t in ComicTemplates.all where t.slots.count == k {
                let losses = (0..<k).map {
                    cropLoss(imageAspect: run[$0].imageAspect,
                             slotAspect: slotAspect(t.slots[$0], pageAspect: pageAspect))
                }
                candidates.append(Candidate(template: t, k: k,
                                            score: losses.reduce(0, +) / Double(k),
                                            maxLoss: losses.max() ?? 0))
            }
        }
        let clean = candidates.filter { $0.maxLoss <= cleanLoss }
        let pool = clean.isEmpty ? candidates : clean
        guard let best = pool.map(\.score).min() else {
            return (ComicTemplates.template(id: "splash"), 1)
        }
        let near = pool.filter { $0.score <= best + scoreTolerance }
        let pick = near.min { a, b in
            a.k != b.k ? a.k > b.k : a.score < b.score
        }!
        return (pick.template, pick.k)
    }

    /// Dialogue lines that get a balloon: lines whose text is blank after trimming are skipped.
    static func nonBlankDialogue(_ lines: [DialogueLine]) -> [DialogueLine] {
        lines.filter { !isBlank($0) }
    }

    static func isBlank(_ line: DialogueLine) -> Bool {
        line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func planBalloons(narration: String?, dialogue: [DialogueLine], rtl: Bool) -> [PlannedBalloon] {
        planBalloonSlots(narration: narration, dialogue: dialogue, rtl: rtl).compactMap { $0 }
    }

    /// Narration gets a caption only if it is not blank after trimming.
    static func hasNarration(_ narration: String?) -> Bool {
        !(narration ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// One slot per source item: the narration caption (if `hasNarration`), then one per
    /// dialogue line in order. Blank lines keep their slot but get no balloon (nil), so slot
    /// indexes line up with dialogue ordinals; stacking and left/right alternation follow the
    /// visible balloons only. The caption text is the trimmed narration.
    ///
    /// Balloons stack from y 0.03 and must end by y 0.97. They are 0.5 wide; a stack too tall for
    /// that is widened (0.7, then 0.9) so each balloon needs fewer rows. Only a stack too tall
    /// even at 0.9 is shrunk (heights and gaps alike) to fit; the renderer may then regrow a
    /// balloon whose text no longer fits at its minimum font size.
    static func planBalloonSlots(narration: String?, dialogue: [DialogueLine], rtl: Bool) -> [PlannedBalloon?] {
        let top = 0.03, bottom = 0.97, gap = 0.02

        /// About 40 characters per row at width 0.5; each row is 0.08 of the panel height.
        func height(_ text: String, width: Double) -> Double {
            0.08 * Double(max(1, Int((Double(text.count) / (80 * width)).rounded(.up))))
        }

        let caption = hasNarration(narration)
            ? narration?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let visibleTexts = (caption.map { [$0] } ?? []) + dialogue.filter { !isBlank($0) }.map(\.text)
        func stackHeight(_ width: Double) -> Double {
            visibleTexts.map { height($0, width: width) }.reduce(0, +)
                + gap * Double(max(0, visibleTexts.count - 1))
        }
        let width = [0.5, 0.7].first { stackHeight($0) <= bottom - top } ?? 0.9
        let total = stackHeight(width)
        let scale = total > bottom - top ? (bottom - top) / total : 1

        var out: [PlannedBalloon?] = []
        var y = top

        func mirrored(_ x: Double) -> Double { rtl ? 1 - x - width : x }

        func make(kind: BalloonKind, text: String, speaker: String?, x: Double) -> PlannedBalloon {
            let frame = CGRect(x: mirrored(x), y: y, width: width, height: height(text, width: width) * scale)
            // The tail points below the balloon, at most to 0.95 unless the balloon ends lower.
            let tail = CGPoint(x: frame.midX, y: min(frame.maxY + 0.12, max(0.95, frame.maxY + 0.03)))
            y = Double(frame.maxY) + gap * scale
            return PlannedBalloon(kind: kind, text: text, speakerName: speaker, frame: frame, tail: tail)
        }

        if let caption {
            out.append(make(kind: .caption, text: caption, speaker: nil, x: 0.03))
        }
        var visible = 0
        for line in dialogue {
            guard !isBlank(line) else { out.append(nil); continue }
            let speaker = line.speakerName.isEmpty ? nil : line.speakerName
            out.append(make(kind: line.kind, text: line.text, speaker: speaker, x: visible % 2 == 0 ? 0.05 : 0.95 - width))
            visible += 1
        }
        keepTailsClear(&out, rtl: rtl)
        return out
    }

    /// A tail points straight down from its balloon. In a widened stack, neighbours overlap side
    /// to side, so that tail would run into the next balloon and be covered by it. Such a tail is
    /// aimed into the strip beside the next balloon (at least 0.1 wide). With no such strip (full
    /// width), it points sideways and down to the middle of the panel margin, halfway into the gap
    /// below, alternating sides in reading order. Captions have no tail and are left alone.
    /// A tail that would still reach a balloon further down (two balloons on the same side with a
    /// short one between them) stops halfway into the gap above it: the renderer leaves out a tail
    /// under a later balloon.
    private static func keepTailsClear(_ slots: inout [PlannedBalloon?], rtl: Bool) {
        let visible = slots.indices.filter { slots[$0] != nil }
        defer {
            for (k, i) in visible.enumerated() {
                guard var b = slots[i], b.kind != .caption else { continue }
                for j in visible.dropFirst(k + 1) {
                    guard let later = slots[j]?.frame, later.minY > b.frame.maxY,
                          (later.minX...later.maxX).contains(b.tail.x), b.tail.y > later.minY - 0.01 else { continue }
                    b.tail.y = (b.frame.maxY + later.minY) / 2
                }
                slots[i] = b
            }
        }
        for (k, i) in visible.enumerated() where k + 1 < visible.count {
            guard var b = slots[i], b.kind != .caption, let next = slots[visible[k + 1]]?.frame,
                  (next.minX...next.maxX).contains(b.tail.x), b.tail.y > next.minY else { continue }
            let left = (b.frame.minX, min(b.frame.maxX, next.minX))
            let right = (max(b.frame.minX, next.maxX), b.frame.maxX)
            let strip = left.1 - left.0 >= right.1 - right.0 ? left : right
            if strip.1 - strip.0 >= 0.1 {
                b.tail.x = (strip.0 + strip.1) / 2
            } else {
                let roomLeft = b.frame.minX, roomRight = 1 - b.frame.maxX
                let left = abs(roomLeft - roomRight) < 1e-9 ? (k.isMultiple(of: 2) != rtl) : roomLeft > roomRight
                b.tail = CGPoint(x: left ? roomLeft / 2 : 1 - roomRight / 2,
                                 y: b.frame.maxY + (next.minY - b.frame.maxY) / 2)
            }
            slots[i] = b
        }
    }
}
