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
    let tail: CGPoint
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

    /// One slot per source item: the narration caption (if narration is non-empty), then one per
    /// dialogue line in order. Blank lines keep their slot but get no balloon (nil), so slot
    /// indexes line up with dialogue ordinals; stacking and left/right alternation follow the
    /// visible balloons only.
    static func planBalloonSlots(narration: String?, dialogue: [DialogueLine], rtl: Bool) -> [PlannedBalloon?] {
        var out: [PlannedBalloon?] = []
        var y = 0.03
        let width = 0.5

        func mirrored(_ x: Double) -> Double { rtl ? 1 - x - width : x }

        func height(_ text: String) -> Double {
            0.08 * Double(max(1, Int((Double(text.count) / 40).rounded(.up))))
        }

        func make(kind: BalloonKind, text: String, speaker: String?, x: Double) -> PlannedBalloon {
            let frame = CGRect(x: mirrored(x), y: y, width: width, height: height(text))
            let tail = CGPoint(x: frame.midX, y: min(frame.maxY + 0.12, 0.95))
            y = Double(frame.maxY) + 0.02
            return PlannedBalloon(kind: kind, text: text, speakerName: speaker, frame: frame, tail: tail)
        }

        if let n = narration, !n.isEmpty {
            out.append(make(kind: .caption, text: n, speaker: nil, x: 0.03))
        }
        var visible = 0
        for line in dialogue {
            guard !isBlank(line) else { out.append(nil); continue }
            let speaker = line.speakerName.isEmpty ? nil : line.speakerName
            out.append(make(kind: line.kind, text: line.text, speaker: speaker, x: visible % 2 == 0 ? 0.05 : 0.45))
            visible += 1
        }
        return out
    }
}
