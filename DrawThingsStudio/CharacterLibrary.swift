//
//  CharacterLibrary.swift
//  DrawThingsStudio
//
//  Character Studio's characters (StoryCharacter with isInLibrary, no project) and the
//  linked copies stories make of them: a story character remembers its source in
//  libraryCharacterId, keeps its own edits, and can be refreshed from the source.
//

import Foundation
import SwiftData

@MainActor
enum CharacterLibrary {

    static let seededKey = "dts.characterLibrarySeeded"

    // MARK: - Queries

    static func libraryCharacters(in context: ModelContext) -> [StoryCharacter] {
        let descriptor = FetchDescriptor<StoryCharacter>(predicate: #Predicate { $0.isInLibrary })
        let all = (try? context.fetch(descriptor)) ?? []
        return all.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The Character Studio character `character` was copied from, if it still exists.
    static func source(of character: StoryCharacter, in library: [StoryCharacter]) -> StoryCharacter? {
        guard let id = character.libraryCharacterId else { return nil }
        return library.first { $0.id == id }
    }

    /// Story characters linked to `libraryCharacter`.
    static func linkedCopies(of libraryCharacter: StoryCharacter, in context: ModelContext) -> [StoryCharacter] {
        let id: UUID? = libraryCharacter.id
        let descriptor = FetchDescriptor<StoryCharacter>(predicate: #Predicate { $0.libraryCharacterId == id })
        return ((try? context.fetch(descriptor)) ?? []).filter { !$0.isInLibrary }
    }

    // MARK: - Creating

    /// A new, empty Character Studio character.
    @discardableResult
    static func newLibraryCharacter(name: String = "New Character", in context: ModelContext) -> StoryCharacter {
        let character = StoryCharacter(name: name)
        character.isInLibrary = true
        context.insert(character)
        return character
    }

    /// The Character Studio character with the same name (ignoring case and outer spaces).
    static func sameNamed(as character: StoryCharacter, in library: [StoryCharacter]) -> StoryCharacter? {
        let name = normalized(character.name)
        guard !name.isEmpty else { return nil }
        return library.first { $0.id != character.id && normalized($0.name) == name }
    }

    private static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Puts a story character into Character Studio and links it there. If Character Studio
    /// already has a character of that name, the story character is linked to it instead of
    /// being copied, so the same character never appears twice.
    @discardableResult
    static func addToLibrary(_ storyCharacter: StoryCharacter, in context: ModelContext) -> StoryCharacter {
        if let existing = sameNamed(as: storyCharacter, in: libraryCharacters(in: context)) {
            storyCharacter.libraryCharacterId = existing.id
            return existing
        }
        let copy = StoryCharacter(name: storyCharacter.name)
        copy.isInLibrary = true
        context.insert(copy)
        copyDetails(from: storyCharacter, to: copy, in: context)
        copy.createdAt = storyCharacter.createdAt
        storyCharacter.libraryCharacterId = copy.id
        return copy
    }

    /// Adds a linked copy of a Character Studio character to `project`.
    @discardableResult
    static func addToProject(_ libraryCharacter: StoryCharacter, project: StoryProject,
                             in context: ModelContext) -> StoryCharacter {
        let nextOrder = (project.characters.map(\.sortOrder).max() ?? -1) + 1
        let copy = StoryCharacter(name: libraryCharacter.name, sortOrder: nextOrder)
        context.insert(copy)
        copyDetails(from: libraryCharacter, to: copy, in: context)
        copy.libraryCharacterId = libraryCharacter.id
        copy.project = project
        project.characters.append(copy)
        project.modifiedAt = Date()
        return copy
    }

    // MARK: - Updating

    /// Replaces a story character's details with its Character Studio source's. Keeps its id,
    /// project and order, so scenes still find it; appearances are matched by name, keeping
    /// the ids scenes use, and appearances the source doesn't have are kept.
    static func update(_ storyCharacter: StoryCharacter, from libraryCharacter: StoryCharacter,
                       in context: ModelContext) {
        copyDetails(from: libraryCharacter, to: storyCharacter, in: context)
        storyCharacter.libraryCharacterId = libraryCharacter.id
        storyCharacter.project?.modifiedAt = Date()
    }

    /// Copies everything but identity (id, project, library flags, order, creation date).
    static func copyDetails(from source: StoryCharacter, to target: StoryCharacter, in context: ModelContext) {
        target.name = source.name
        target.promptFragment = source.promptFragment
        target.negativePromptFragment = source.negativePromptFragment
        target.physicalDescription = source.physicalDescription
        target.clothingDefault = source.clothingDefault
        target.age = source.age
        target.species = source.species
        target.primaryReferenceImageData = source.primaryReferenceImageData
        target.loraFilename = source.loraFilename
        target.loraWeight = source.loraWeight
        target.moodboardWeight = source.moodboardWeight
        target.preferredSeed = source.preferredSeed

        let existing = target.appearances
        let sourceDefault = source.sortedAppearances.first { $0.isDefault }?.name
        for appearance in source.sortedAppearances {
            let match = existing.first { $0.name == appearance.name }
            let copy = match ?? {
                let new = CharacterAppearance(name: appearance.name)
                context.insert(new)
                new.character = target
                target.appearances.append(new)
                return new
            }()
            copy.promptOverride = appearance.promptOverride
            copy.clothingOverride = appearance.clothingOverride
            copy.expressionOverride = appearance.expressionOverride
            copy.physicalChanges = appearance.physicalChanges
            copy.referenceImageData = appearance.referenceImageData
            copy.loraFilenameOverride = appearance.loraFilenameOverride
            copy.loraWeightOverride = appearance.loraWeightOverride
            copy.isDefault = appearance.isDefault
            copy.sortOrder = appearance.sortOrder
        }
        // Only one default: the source's, when it has one.
        if let sourceDefault {
            for appearance in target.appearances where appearance.name != sourceDefault {
                appearance.isDefault = false
            }
        }
    }

    // MARK: - Deleting

    /// Deletes a Character Studio character; its story copies stay and lose the link.
    static func delete(_ libraryCharacter: StoryCharacter, in context: ModelContext) {
        guard libraryCharacter.isInLibrary else { return }
        for copy in linkedCopies(of: libraryCharacter, in: context) {
            copy.libraryCharacterId = nil
        }
        context.delete(libraryCharacter)
    }

    // MARK: - First launch

    /// Once: puts every story character that isn't linked yet into Character Studio (same-named
    /// characters share one Character Studio character). Returns how many were linked.
    @discardableResult
    static func seedIfNeeded(in context: ModelContext, defaults: UserDefaults = .standard) -> Int {
        guard !defaults.bool(forKey: seededKey) else { return 0 }
        let descriptor = FetchDescriptor<StoryCharacter>(predicate: #Predicate { !$0.isInLibrary })
        let storyCharacters = ((try? context.fetch(descriptor)) ?? [])
            .filter { $0.project != nil && $0.libraryCharacterId == nil }
            .sorted { $0.createdAt < $1.createdAt }
        for character in storyCharacters {
            addToLibrary(character, in: context)
        }
        defaults.set(true, forKey: seededKey)
        return storyCharacters.count
    }
}
