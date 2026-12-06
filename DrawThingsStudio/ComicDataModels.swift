//
//  ComicDataModels.swift
//  DrawThingsStudio
//
//  SwiftData models for the comic workflow (pages, panel placements, balloons)
//  plus dialogue-line value types. All additions are additive/defaulted.
//

import Foundation
import SwiftData

// MARK: - Value types

enum BalloonKind: String, Codable, CaseIterable {
    case speech, thought, shout, caption
}

struct DialogueLine: Codable, Equatable, Hashable {
    var speakerCharacterId: UUID?
    var speakerName: String
    var text: String
    var kind: BalloonKind
}

extension DialogueLine {
    /// Converts legacy free-text dialogue into lines. Each non-empty line of the form
    /// "Name: text" splits at the first colon; other lines get an empty speaker name. Speakers
    /// matching a character's name (case-insensitive) are linked to that character.
    static func parseLegacy(_ text: String, characters: [StoryCharacter]) -> [DialogueLine] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            guard let colon = line.firstIndex(of: ":") else {
                return DialogueLine(speakerCharacterId: nil, speakerName: "", text: line, kind: .speech)
            }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            let body = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let match = characters.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            return DialogueLine(speakerCharacterId: match?.id, speakerName: match?.name ?? name,
                                text: body, kind: .speech)
        }
    }
}

// MARK: - Schema

/// Single source of truth for the SwiftData model list (app + tests).
enum AppSchema {
    static let models: [any PersistentModel.Type] = [
        SavedWorkflow.self,
        ModelConfig.self,
        SavedPipeline.self,
        StoryProject.self,
        StoryCharacter.self,
        CharacterAppearance.self,
        StorySetting.self,
        StoryChapter.self,
        StoryScene.self,
        SceneCharacterPresence.self,
        SceneVariant.self,
        ComicPage.self,
        ComicPanelPlacement.self,
        ComicBalloon.self
    ]

    static var schema: Schema { Schema(models) }
}

// MARK: - Models

@Model
class ComicPage {
    var id: UUID = UUID()
    var sortOrder: Int = 0
    var templateId: String = ""
    var chapter: StoryChapter?

    @Relationship(deleteRule: .cascade, inverse: \ComicPanelPlacement.page)
    var placements: [ComicPanelPlacement] = []

    init(sortOrder: Int = 0, templateId: String = "") {
        self.id = UUID()
        self.sortOrder = sortOrder
        self.templateId = templateId
    }
}

@Model
class ComicPanelPlacement {
    var id: UUID = UUID()
    var slotIndex: Int = 0
    var sceneId: UUID = UUID()
    var cropZoom: Double = 1.0
    /// Normalized -1…1
    var cropOffsetX: Double = 0
    var cropOffsetY: Double = 0
    var page: ComicPage?

    @Relationship(deleteRule: .cascade, inverse: \ComicBalloon.placement)
    var balloons: [ComicBalloon] = []

    init(slotIndex: Int = 0, sceneId: UUID, cropZoom: Double = 1.0,
         cropOffsetX: Double = 0, cropOffsetY: Double = 0) {
        self.id = UUID()
        self.slotIndex = slotIndex
        self.sceneId = sceneId
        self.cropZoom = cropZoom
        self.cropOffsetX = cropOffsetX
        self.cropOffsetY = cropOffsetY
    }
}

@Model
class ComicBalloon {
    var id: UUID = UUID()
    var kindRaw: String = BalloonKind.speech.rawValue
    var text: String = ""
    var speakerName: String?
    /// Normalized 0…1 within panel, origin top-left
    var x: Double = 0
    var y: Double = 0
    var width: Double = 0.3
    var height: Double = 0.2
    /// Normalized; ignored for caption
    var tailX: Double = 0
    var tailY: Double = 0
    var userEdited: Bool = false
    var sortOrder: Int = 0
    /// Where an auto-planned balloon came from, so user-edited balloons can be matched to their
    /// source after scene edits: "narration" | "dialogue"; nil for user-added (and pre-fix) balloons.
    var sourceRole: String? = nil
    /// The source line's text when last matched (dialogue only).
    var sourceText: String? = nil
    /// The source line's dialogue ordinal and the dialogue line count when last matched.
    var sourceIndex: Int? = nil
    var sourceCount: Int? = nil
    var placement: ComicPanelPlacement?

    var kind: BalloonKind {
        get { BalloonKind(rawValue: kindRaw) ?? .speech }
        set { kindRaw = newValue.rawValue }
    }

    init(kind: BalloonKind = .speech, text: String = "", speakerName: String? = nil,
         x: Double = 0, y: Double = 0, width: Double = 0.3, height: Double = 0.2,
         tailX: Double = 0, tailY: Double = 0,
         userEdited: Bool = false, sortOrder: Int = 0) {
        self.id = UUID()
        self.kindRaw = kind.rawValue
        self.text = text
        self.speakerName = speakerName
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.tailX = tailX
        self.tailY = tailY
        self.userEdited = userEdited
        self.sortOrder = sortOrder
    }
}
