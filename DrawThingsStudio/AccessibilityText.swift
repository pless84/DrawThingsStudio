//
//  AccessibilityText.swift
//  DrawThingsStudio
//
//  What VoiceOver reads for Story Studio and Comic items. Kept apart from the views so the
//  wording is consistent and testable.
//

import Foundation

enum AccessibilityText {
    /// "Variant 2 of 3".
    static func variantLabel(index: Int, count: Int) -> String {
        "Variant \(index + 1) of \(count)"
    }

    /// "approved, selected", "selected", "approved" or "".
    static func variantValue(isApproved: Bool, isSelected: Bool) -> String {
        [isApproved ? "approved" : nil, isSelected ? "selected" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    /// A panel row in the navigator: "approved", "has image" or "not generated".
    static func panelValue(isApproved: Bool, hasImage: Bool) -> String {
        if isApproved { return "approved" }
        return hasImage ? "has image" : "not generated"
    }

    /// A comic panel on the page: "Panel 2: <scene title>".
    static func comicPanelLabel(slot: Int, title: String) -> String {
        title.isEmpty ? "Panel \(slot + 1)" : "Panel \(slot + 1): \(title)"
    }

    /// A balloon: "Ann, speech: Hello there" or "Caption: Meanwhile…".
    static func balloonLabel(kind: BalloonKind, speaker: String?, text: String) -> String {
        let kindName: String
        switch kind {
        case .speech: kindName = "speech"
        case .thought: kindName = "thought"
        case .shout: kindName = "shout"
        case .caption: kindName = "Caption"
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = trimmed.isEmpty ? "empty" : trimmed
        if kind == .caption { return "\(kindName): \(body)" }
        if let speaker, !speaker.isEmpty { return "\(speaker), \(kindName): \(body)" }
        return "\(kindName.prefix(1).uppercased() + kindName.dropFirst()) balloon: \(body)"
    }
}
