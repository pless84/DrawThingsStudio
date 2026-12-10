//
//  ShortcutCatalog.swift
//  DrawThingsStudio
//
//  Every keyboard shortcut in one place. The menu commands bind their keys from these entries
//  and Help → Keyboard Shortcuts lists them, so the two cannot drift apart.
//

import SwiftUI

/// Where a shortcut works. Menu shortcuts in different contexts may share keys: only the open
/// section's menu item holds the key equivalent (`KeyboardShortcut.when`).
enum ShortcutContext: String, CaseIterable, Identifiable {
    case anywhere = "Anywhere"
    case storyFlow = "StoryFlow"
    case generateImage = "Generate Image"
    case storyStudio = "Story Studio"
    case comic = "Comic Layout"
    case characterStudio = "Character Studio"
    case navigatorList = "Panel, page and character lists"
    case variantStrip = "Variant strip"
    case comicPage = "Comic page"

    var id: String { rawValue }

    /// Keys typed in a focused view (no menu item), not global key equivalents.
    var isFocusedView: Bool {
        switch self {
        case .navigatorList, .variantStrip, .comicPage: return true
        default: return false
        }
    }

    /// Shown under the context's heading in the shortcuts window.
    var note: String? {
        switch self {
        case .navigatorList: return "Click a list (or Tab to it) first."
        case .variantStrip: return "Click a variant first."
        case .comicPage: return "Click the page first."
        default: return nil
        }
    }
}

struct ShortcutEntry: Identifiable, Hashable {
    let title: String
    let key: KeyEquivalent
    let modifiers: EventModifiers
    let context: ShortcutContext
    /// Shown instead of the key itself, for entries that stand for several keys (⌘1…⌘9).
    var displayOverride: String?

    var id: String { "\(context.rawValue)|\(title)" }

    static func == (a: ShortcutEntry, b: ShortcutEntry) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var keyboardShortcut: KeyboardShortcut { KeyboardShortcut(key, modifiers: modifiers) }

    /// "⇧⌘A", "⌥⌘↑", "Space".
    var display: String {
        if let displayOverride { return displayOverride }
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s + Self.keyName(key)
    }

    /// The keys in words, for VoiceOver: "Option Command Up Arrow".
    var spoken: String {
        if let displayOverride {
            return displayOverride.replacingOccurrences(of: "⌘", with: "Command ")
                .replacingOccurrences(of: "…", with: "to")
                .replacingOccurrences(of: "← → ↑ ↓", with: "Arrow keys")
        }
        var words: [String] = []
        if modifiers.contains(.control) { words.append("Control") }
        if modifiers.contains(.option) { words.append("Option") }
        if modifiers.contains(.shift) { words.append("Shift") }
        if modifiers.contains(.command) { words.append("Command") }
        let name: String
        switch key {
        case .upArrow: name = "Up Arrow"
        case .downArrow: name = "Down Arrow"
        case .leftArrow: name = "Left Arrow"
        case .rightArrow: name = "Right Arrow"
        case .return: name = "Return"
        case .delete: name = "Delete"
        case .deleteForward: name = "Forward Delete"
        case .escape: name = "Escape"
        case .tab: name = "Tab"
        case .space: name = "Space"
        case ".": name = "Period"
        case ",": name = "Comma"
        case "/": name = "Slash"
        case "=": name = "Equals"
        case "-": name = "Minus"
        default: name = String(key.character).uppercased()
        }
        return (words + [name]).joined(separator: " ")
    }

    /// "Next panel (⌥⌘↓)": a tooltip naming the shortcut.
    func tooltip(_ text: String) -> String { "\(text) (\(display))" }

    static func keyName(_ key: KeyEquivalent) -> String {
        switch key {
        case .upArrow: return "↑"
        case .downArrow: return "↓"
        case .leftArrow: return "←"
        case .rightArrow: return "→"
        case .return: return "↩"
        case .delete: return "⌫"
        case .deleteForward: return "⌦"
        case .escape: return "⎋"
        case .tab: return "⇥"
        case .space: return "Space"
        default: return String(key.character).uppercased()
        }
    }

    /// Same keys and modifiers.
    func sharesKeys(with other: ShortcutEntry) -> Bool {
        displayOverride == nil && other.displayOverride == nil
            && key == other.key && modifiers == other.modifiers
    }
}

extension KeyboardShortcut {
    /// The entry's shortcut while `active`, else none (see `when(_:_:_:)`).
    static func when(_ active: Bool, _ entry: ShortcutEntry) -> KeyboardShortcut? {
        active ? entry.keyboardShortcut : nil
    }
}

extension EventModifiers {
    /// Only the keys a person holds down (⌘ ⌥ ⌃ ⇧). macOS also flags arrow and function keys with
    /// numeric-pad and function bits, and Caps Lock adds its own, so a plain ↑ never has empty `modifiers`.
    var held: EventModifiers { intersection([.command, .option, .control, .shift]) }
}

// MARK: - The catalog

enum Shortcut {
    private static func entry(_ title: String, _ key: KeyEquivalent, _ modifiers: EventModifiers = .command,
                              _ context: ShortcutContext, display: String? = nil) -> ShortcutEntry {
        ShortcutEntry(title: title, key: key, modifiers: modifiers, context: context, displayOverride: display)
    }

    // Anywhere
    static let goTo = entry("Go to sidebar section 1–9", "1", .command, .anywhere, display: "⌘1 … ⌘9")
    static let toggleSidebar = entry("Show or hide the sidebar", "s", [.control, .command], .anywhere)
    static let newItem = entry("New workflow, scene or character (follows the section)", "n", .command, .anywhere)
    static let keyboardShortcuts = entry("Keyboard Shortcuts", "/", .command, .anywhere)
    static let settings = entry("Settings", ",", .command, .anywhere)

    // StoryFlow
    static let openWorkflow = entry("Open Workflow…", "o", .command, .storyFlow)
    static let saveWorkflow = entry("Save Workflow…", "s", .command, .storyFlow)
    static let duplicateInstruction = entry("Duplicate Instruction", "d", .command, .storyFlow)
    static let moveUp = entry("Move Up", .upArrow, [.option, .command], .storyFlow)
    static let moveDown = entry("Move Down", .downArrow, [.option, .command], .storyFlow)
    static let validate = entry("Validate", "v", [.shift, .command], .storyFlow)
    static let copyJSON = entry("Copy JSON to Clipboard", "c", [.shift, .command], .storyFlow)
    static let deleteInstruction = entry("Delete Instruction (instruction list focused)", .delete, [], .storyFlow)

    // Generate Image
    static let generateImage = entry("Generate", .return, .command, .generateImage)

    // Story Studio
    static let newChapter = entry("New Chapter", "n", [.shift, .command], .storyStudio)
    static let previousPanel = entry("Previous Panel", .upArrow, [.option, .command], .storyStudio)
    static let nextPanel = entry("Next Panel", .downArrow, [.option, .command], .storyStudio)
    static let generatePanel = entry("Generate Panel", .return, .command, .storyStudio)
    static let generateChapter = entry("Generate Chapter", .return, [.shift, .command], .storyStudio)
    static let cancelGeneration = entry("Cancel Generation", ".", .command, .storyStudio)
    static let previousVariant = entry("Previous Variant", .leftArrow, [.option, .command], .storyStudio)
    static let nextVariant = entry("Next Variant", .rightArrow, [.option, .command], .storyStudio)
    static let approveVariant = entry("Approve or Unapprove Variant", "a", [.shift, .command], .storyStudio)
    static let switchMode = entry("Switch Scenes / Comic Layout", "m", [.shift, .command], .storyStudio)

    // Comic Layout
    static let previousPage = entry("Previous Page", .upArrow, [.option, .command], .comic)
    static let nextPage = entry("Next Page", .downArrow, [.option, .command], .comic)
    static let autoLayout = entry("Auto-Layout Chapter", "l", [.shift, .command], .comic)
    static let zoomIn = entry("Zoom In Panel", "=", .command, .comic)
    static let zoomOut = entry("Zoom Out Panel", "-", .command, .comic)
    static let resetCrop = entry("Reset Panel Crop", "0", .command, .comic)
    static let exportPDF = entry("Export PDF…", "e", .command, .comic)
    static let exportCBZ = entry("Export CBZ…", "e", [.shift, .command], .comic)
    static let switchModeComic = entry("Switch Scenes / Comic Layout", "m", [.shift, .command], .comic)

    // Character Studio
    static let previousCharacter = entry("Previous Character", .upArrow, [.option, .command], .characterStudio)
    static let nextCharacter = entry("Next Character", .downArrow, [.option, .command], .characterStudio)
    static let generateReference = entry("Generate Reference Image", .return, .command, .characterStudio)

    // Focused lists
    static let listPrevious = entry("Previous item", .upArrow, [], .navigatorList)
    static let listNext = entry("Next item", .downArrow, [], .navigatorList)

    // Variant strip
    static let stripPrevious = entry("Previous variant", .leftArrow, [], .variantStrip)
    static let stripNext = entry("Next variant", .rightArrow, [], .variantStrip)
    static let stripApprove = entry("Approve or unapprove", .space, [], .variantStrip)
    static let stripDelete = entry("Delete variant (moves its image to the Trash)", .delete, .command, .variantStrip)

    // Comic page
    static let pageNextElement = entry("Next panel or balloon", .tab, [], .comicPage)
    static let pagePreviousElement = entry("Previous panel or balloon", .tab, .shift, .comicPage)
    static let pageNudge = entry("Move balloon or pan crop (⇧ for 10 pt)", .rightArrow, [], .comicPage,
                                 display: "← → ↑ ↓")
    static let pageEditText = entry("Edit balloon text", .return, [], .comicPage)
    static let pageDeselect = entry("Deselect", .escape, [], .comicPage)
    static let pageDeleteBalloon = entry("Delete balloon", .delete, [], .comicPage)
    static let pageAddBalloon = entry("Add speech balloon to the panel", "b", [], .comicPage)

    static let all: [ShortcutEntry] = [
        goTo, toggleSidebar, newItem, keyboardShortcuts, settings,
        openWorkflow, saveWorkflow, duplicateInstruction, moveUp, moveDown, validate, copyJSON, deleteInstruction,
        generateImage,
        newChapter, previousPanel, nextPanel, generatePanel, generateChapter, cancelGeneration,
        previousVariant, nextVariant, approveVariant, switchMode,
        previousPage, nextPage, autoLayout, zoomIn, zoomOut, resetCrop, exportPDF, exportCBZ, switchModeComic,
        previousCharacter, nextCharacter, generateReference,
        listPrevious, listNext,
        stripPrevious, stripNext, stripApprove, stripDelete,
        pageNextElement, pagePreviousElement, pageNudge, pageEditText, pageDeselect, pageDeleteBalloon, pageAddBalloon,
    ]

    /// Entries grouped by context, in catalog order.
    static var byContext: [(context: ShortcutContext, entries: [ShortcutEntry])] {
        ShortcutContext.allCases.compactMap { context in
            let entries = all.filter { $0.context == context }
            return entries.isEmpty ? nil : (context, entries)
        }
    }

    /// Pairs of entries that would compete for the same keys: same context, or one of them
    /// works anywhere (menu shortcuts only; focused-view keys only act in their view).
    static var conflicts: [(ShortcutEntry, ShortcutEntry)] {
        var result: [(ShortcutEntry, ShortcutEntry)] = []
        for (i, a) in all.enumerated() {
            for b in all[(i + 1)...] where a.sharesKeys(with: b) {
                let sameContext = a.context == b.context
                let global = (a.context == .anywhere && !b.context.isFocusedView)
                    || (b.context == .anywhere && !a.context.isFocusedView)
                if sameContext || global { result.append((a, b)) }
            }
        }
        return result
    }
}
