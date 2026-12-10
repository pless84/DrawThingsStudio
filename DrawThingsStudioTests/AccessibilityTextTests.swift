import XCTest
@testable import DrawThingsStudio

/// What VoiceOver reads for variants, panels and balloons.
final class AccessibilityTextTests: XCTestCase {

    func testVariantLabelAndValue() {
        XCTAssertEqual(AccessibilityText.variantLabel(index: 1, count: 3), "Variant 2 of 3")
        XCTAssertEqual(AccessibilityText.variantValue(isApproved: true, isSelected: true), "approved, selected")
        XCTAssertEqual(AccessibilityText.variantValue(isApproved: false, isSelected: true), "selected")
        XCTAssertEqual(AccessibilityText.variantValue(isApproved: true, isSelected: false), "approved")
        XCTAssertEqual(AccessibilityText.variantValue(isApproved: false, isSelected: false), "")
    }

    func testPanelValue() {
        XCTAssertEqual(AccessibilityText.panelValue(isApproved: true, hasImage: true), "approved")
        XCTAssertEqual(AccessibilityText.panelValue(isApproved: false, hasImage: true), "has image")
        XCTAssertEqual(AccessibilityText.panelValue(isApproved: false, hasImage: false), "not generated")
    }

    func testComicPanelLabel() {
        XCTAssertEqual(AccessibilityText.comicPanelLabel(slot: 0, title: "Kickoff"), "Panel 1: Kickoff")
        XCTAssertEqual(AccessibilityText.comicPanelLabel(slot: 2, title: ""), "Panel 3")
    }

    func testBalloonLabel() {
        XCTAssertEqual(AccessibilityText.balloonLabel(kind: .speech, speaker: "Ann", text: "Hello"), "Ann, speech: Hello")
        XCTAssertEqual(AccessibilityText.balloonLabel(kind: .shout, speaker: nil, text: "Goal!"), "Shout balloon: Goal!")
        XCTAssertEqual(AccessibilityText.balloonLabel(kind: .thought, speaker: "", text: " hmm "), "Thought balloon: hmm")
        XCTAssertEqual(AccessibilityText.balloonLabel(kind: .caption, speaker: "Ann", text: "Meanwhile…"), "Caption: Meanwhile…")
        XCTAssertEqual(AccessibilityText.balloonLabel(kind: .speech, speaker: "Ann", text: "  "), "Ann, speech: empty")
    }
}
