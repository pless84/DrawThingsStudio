import XCTest
@testable import DrawThingsStudio

final class ComicAutoLayoutTests: XCTestCase {

    private func panel(_ hint: String?, aspect: Double = 1.0) -> LayoutInputPanel {
        LayoutInputPanel(sceneId: UUID(), hint: hint, imageAspect: aspect)
    }

    func testEveryTemplateSlotsInsideUnitRectAndNonOverlapping() {
        XCTAssertEqual(ComicTemplates.all.map(\.id),
                       ["splash", "stack2", "rows3", "grid2x2", "grid2x3", "bigTop2", "wide1grid2x2"])
        XCTAssertEqual(ComicTemplates.all.map { $0.slots.count }, [1, 2, 3, 4, 6, 3, 5])
        for t in ComicTemplates.all {
            for s in t.slots {
                XCTAssertGreaterThan(s.width, 0)
                XCTAssertGreaterThan(s.height, 0)
                XCTAssertGreaterThanOrEqual(s.minX, -1e-9, t.id)
                XCTAssertGreaterThanOrEqual(s.minY, -1e-9, t.id)
                XCTAssertLessThanOrEqual(s.maxX, 1 + 1e-9, t.id)
                XCTAssertLessThanOrEqual(s.maxY, 1 + 1e-9, t.id)
            }
            for i in 0..<t.slots.count {
                for j in (i + 1)..<max(t.slots.count, i + 1) {
                    let inter = t.slots[i].intersection(t.slots[j])
                    XCTAssertTrue(inter.isNull || inter.isEmpty, "\(t.id) \(i)/\(j)")
                }
            }
        }
    }

    func testTemplateLookupFallsBackToGrid2x2() {
        XCTAssertEqual(ComicTemplates.template(id: "nope").id, "grid2x2")
        XCTAssertEqual(ComicTemplates.template(id: "rows3").id, "rows3")
    }

    func testRTLMirrorsSlots() {
        let t = ComicTemplates.template(id: "grid2x2")
        let ltr = ComicTemplates.slots(for: t, rtl: false)
        let rtl = ComicTemplates.slots(for: t, rtl: true)
        XCTAssertEqual(rtl[0].minX, 1 - ltr[0].maxX, accuracy: 1e-9)
        XCTAssertEqual(rtl[0].width, ltr[0].width, accuracy: 1e-9)
        XCTAssertEqual(rtl[0].minY, ltr[0].minY, accuracy: 1e-9)
    }

    func testPageRectsApplyMargin() {
        let splash = ComicTemplates.template(id: "splash")
        let r = ComicTemplates.pageRects(for: splash, pageSize: CGSize(width: 600, height: 900), rtl: false)
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].minX, 30, accuracy: 1e-6)
        XCTAssertEqual(r[0].minY, 30, accuracy: 1e-6)
        XCTAssertEqual(r[0].width, 540, accuracy: 1e-6)
        XCTAssertEqual(r[0].height, 840, accuracy: 1e-6)
    }

    func testFullPanelGetsSplashPage() {
        let ps = [panel("half"), panel("full"), panel("half")]
        let pages = ComicAutoLayout.planPages(ps, pageAspect: 0.646)
        XCTAssertEqual(pages.count, 3)
        XCTAssertEqual(pages[1].templateId, "splash")
        XCTAssertEqual(pages[1].sceneIds, [ps[1].sceneId])
    }

    func testAllScenesPlacedExactlyOnceInOrder() {
        let hints: [String?] = ["half", "quarter", "wide", nil, "half", "quarter", "quarter", "wide", "half", "half", "quarter"]
        let ps = hints.enumerated().map { panel($0.element, aspect: $0.offset % 2 == 0 ? 1.0 : 1.5) }
        let pages = ComicAutoLayout.planPages(ps, pageAspect: 0.646)
        XCTAssertEqual(pages.flatMap(\.sceneIds), ps.map(\.sceneId))
        for p in pages {
            XCTAssertEqual(ComicTemplates.template(id: p.templateId).slots.count, p.sceneIds.count)
        }
    }

    func testWidePanelsPreferRowTemplates() {
        let ps = (0..<3).map { _ in panel("wide", aspect: 2.5) }
        let pages = ComicAutoLayout.planPages(ps, pageAspect: 0.646)
        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages[0].templateId, "rows3")
    }

    func testCropLossZeroForMatchingAspect() {
        XCTAssertEqual(ComicAutoLayout.cropLoss(imageAspect: 1.5, slotAspect: 1.5), 0, accuracy: 1e-12)
    }

    func testCropLossHalfFor2to1In1to1() {
        XCTAssertEqual(ComicAutoLayout.cropLoss(imageAspect: 2, slotAspect: 1), 0.5, accuracy: 1e-12)
        XCTAssertEqual(ComicAutoLayout.cropLoss(imageAspect: 1, slotAspect: 2), 0.5, accuracy: 1e-12)
    }

    func testNarrationBecomesCaptionTopLeft() {
        let b = ComicAutoLayout.planBalloons(narration: "Meanwhile...", dialogue: [], rtl: false)
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b[0].kind, .caption)
        XCTAssertEqual(b[0].frame.minX, 0.03, accuracy: 1e-9)
        XCTAssertEqual(b[0].frame.minY, 0.03, accuracy: 1e-9)
        XCTAssertEqual(b[0].frame.width, 0.5, accuracy: 1e-9)
        let r = ComicAutoLayout.planBalloons(narration: "Meanwhile...", dialogue: [], rtl: true)
        XCTAssertEqual(r[0].frame.minX, 0.47, accuracy: 1e-9)
    }

    func testDialogueStacksInReadingOrder() {
        let lines = (0..<4).map { DialogueLine(speakerCharacterId: nil, speakerName: "A\($0)",
                                               text: String(repeating: "x", count: 10 + $0 * 30), kind: .speech) }
        let b = ComicAutoLayout.planBalloons(narration: "N", dialogue: lines, rtl: false)
        XCTAssertEqual(b.count, 5)
        for i in 1..<b.count { XCTAssertGreaterThanOrEqual(b[i].frame.minY, b[i - 1].frame.minY) }
        XCTAssertEqual(b[1].frame.minY, b[0].frame.maxY + 0.02, accuracy: 1e-9)
        XCTAssertEqual(b[1].frame.minX, 0.05, accuracy: 1e-9)
        XCTAssertEqual(b[2].frame.minX, 0.45, accuracy: 1e-9)
        XCTAssertEqual(b[1].speakerName, "A0")
        XCTAssertEqual(b[1].tail.x, b[1].frame.midX, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(b[4].tail.y, 0.95)
        let noCaption = ComicAutoLayout.planBalloons(narration: nil, dialogue: lines, rtl: false)
        XCTAssertEqual(noCaption[0].frame.minY, 0.03, accuracy: 1e-9)
        let rtl = ComicAutoLayout.planBalloons(narration: nil, dialogue: lines, rtl: true)
        XCTAssertEqual(rtl[0].frame.minX, 1 - 0.05 - 0.5, accuracy: 1e-9)
    }

    func testBlankDialogueLineProducesNoBalloon() {
        let lines = ["Hi", "   ", "\n\t", "", "Bye"].map {
            DialogueLine(speakerCharacterId: nil, speakerName: "A", text: $0, kind: .speech)
        }
        let b = ComicAutoLayout.planBalloons(narration: nil, dialogue: lines, rtl: false)
        XCTAssertEqual(b.map(\.text), ["Hi", "Bye"])
        // Alternation follows the visible balloons, not the raw line index.
        XCTAssertEqual(b[1].frame.minX, 0.45, accuracy: 1e-9)
        XCTAssertTrue(ComicAutoLayout.nonBlankDialogue(lines).map(\.text) == ["Hi", "Bye"])
    }
}
