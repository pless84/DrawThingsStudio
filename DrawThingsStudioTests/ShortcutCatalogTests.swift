import XCTest
import SwiftUI
@testable import DrawThingsStudio

/// The shortcut catalog that drives the menus and Help → Keyboard Shortcuts.
final class ShortcutCatalogTests: XCTestCase {

    func testNoTwoShortcutsCompeteForTheSameKeys() {
        let conflicts = Shortcut.conflicts.map { "\($0.0.id) ↔ \($0.1.id) (\($0.0.display))" }
        XCTAssertEqual(conflicts, [], "same keys in the same context, or clashing with an app-wide one")
    }

    func testConflictCheckCatchesAClash() {
        let a = ShortcutEntry(title: "A", key: "x", modifiers: .command, context: .comic)
        let b = ShortcutEntry(title: "B", key: "x", modifiers: .command, context: .comic)
        let c = ShortcutEntry(title: "C", key: "x", modifiers: .command, context: .storyFlow)
        XCTAssertTrue(a.sharesKeys(with: b))
        XCTAssertTrue(a.sharesKeys(with: c), "same keys; allowed only because the contexts differ")
        XCTAssertFalse(a.sharesKeys(with: ShortcutEntry(title: "D", key: "x", modifiers: [.command, .shift], context: .comic)))
    }

    func testGoToDigitsAreNotUsedElsewhere() {
        let digits = Set(SidebarItem.goToItems.compactMap(\.goToDigit))
        XCTAssertEqual(digits.count, 9)
        for entry in Shortcut.all where entry.displayOverride == nil && entry.modifiers == .command {
            XCTAssertFalse(digits.contains(entry.key.character), "\(entry.id) uses ⌘\(entry.key.character)")
        }
    }

    func testIdsAreUnique() {
        let ids = Shortcut.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testDisplayAndSpokenForms() {
        XCTAssertEqual(Shortcut.previousPanel.display, "⌥⌘↑")
        XCTAssertEqual(Shortcut.approveVariant.display, "⇧⌘A")
        XCTAssertEqual(Shortcut.toggleSidebar.display, "⌃⌘S")
        XCTAssertEqual(Shortcut.stripApprove.display, "Space")
        XCTAssertEqual(Shortcut.goTo.display, "⌘1 … ⌘9")
        XCTAssertEqual(Shortcut.previousPanel.spoken, "Option Command Up Arrow")
        XCTAssertEqual(Shortcut.cancelGeneration.spoken, "Command Period")
        XCTAssertEqual(Shortcut.nextPanel.tooltip("Next panel"), "Next panel (⌥⌘↓)")
    }

    func testEveryContextIsListedOnce() {
        let contexts = Shortcut.byContext.map(\.context)
        XCTAssertEqual(contexts, ShortcutContext.allCases, "each context has entries, in order")
        XCTAssertEqual(Shortcut.byContext.flatMap(\.entries).count, Shortcut.all.count)
    }

    /// Arrow keys arrive with the numeric-pad flag (and Caps Lock may be on): a plain ↑ still counts as plain.
    func testHeldModifiersIgnoreNumericPadAndCapsLock() {
        XCTAssertTrue(EventModifiers.numericPad.held.isEmpty)
        XCTAssertTrue(EventModifiers([.numericPad, .capsLock]).held.isEmpty)
        XCTAssertEqual(EventModifiers([.numericPad, .shift]).held, .shift)
        XCTAssertEqual(EventModifiers([.command, .capsLock]).held, .command)
    }
}
