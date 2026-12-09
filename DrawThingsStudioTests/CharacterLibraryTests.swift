import XCTest
import SwiftData
@testable import DrawThingsStudio

@MainActor
final class CharacterLibraryTests: XCTestCase {

    private var container: ModelContainer!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        let config = ModelConfiguration(schema: AppSchema.schema, isStoredInMemoryOnly: true)
        container = try ModelContainer(for: AppSchema.schema, configurations: [config])
        suiteName = "CharacterLibraryTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        container = nil
    }

    private var context: ModelContext { container.mainContext }

    private func makeProject(_ name: String = "P") -> StoryProject {
        let project = StoryProject(name: name)
        context.insert(project)
        return project
    }

    private func makeStoryCharacter(_ name: String, in project: StoryProject) -> StoryCharacter {
        let c = StoryCharacter(name: name, promptFragment: "\(name) look", loraFilename: "\(name).ckpt",
                               loraWeight: 0.7, sortOrder: project.characters.count)
        context.insert(c)
        c.project = project
        project.characters.append(c)
        return c
    }

    private func addAppearance(_ name: String, to character: StoryCharacter, prompt: String) -> CharacterAppearance {
        let a = CharacterAppearance(name: name, promptOverride: prompt)
        context.insert(a)
        a.character = character
        character.appearances.append(a)
        return a
    }

    // MARK: - Seeding

    func testSeedCopiesStoryCharactersOnceAndLinksThem() throws {
        let project = makeProject()
        let jack = makeStoryCharacter("Jack", in: project)
        jack.primaryReferenceImageData = Data([1, 2, 3])
        _ = addAppearance("Winter", to: jack, prompt: "coat")
        let maya = makeStoryCharacter("Maya", in: project)

        XCTAssertEqual(CharacterLibrary.seedIfNeeded(in: context, defaults: defaults), 2)

        let library = CharacterLibrary.libraryCharacters(in: context)
        XCTAssertEqual(library.map(\.name), ["Jack", "Maya"])
        let jackCopy = try XCTUnwrap(library.first { $0.name == "Jack" })
        XCTAssertTrue(jackCopy.isInLibrary)
        XCTAssertNil(jackCopy.project)
        XCTAssertNil(jackCopy.libraryCharacterId)
        XCTAssertNotEqual(jackCopy.id, jack.id)
        XCTAssertEqual(jackCopy.promptFragment, "Jack look")
        XCTAssertEqual(jackCopy.loraFilename, "Jack.ckpt")
        XCTAssertEqual(jackCopy.primaryReferenceImageData, Data([1, 2, 3]))
        XCTAssertEqual(jackCopy.appearances.map(\.promptOverride), ["coat"])
        XCTAssertEqual(jack.libraryCharacterId, jackCopy.id)
        XCTAssertEqual(maya.libraryCharacterId, library.first { $0.name == "Maya" }?.id)
        // The story is untouched apart from the link.
        XCTAssertEqual(project.characters.count, 2)

        // Second run does nothing, even for a new story character.
        _ = makeStoryCharacter("Chloe", in: project)
        XCTAssertEqual(CharacterLibrary.seedIfNeeded(in: context, defaults: defaults), 0)
        XCTAssertEqual(CharacterLibrary.libraryCharacters(in: context).count, 2)
    }

    // MARK: - Adding to a story

    func testAddToProjectMakesLinkedCopyAtTheEnd() throws {
        let project = makeProject()
        _ = makeStoryCharacter("Jack", in: project)
        let maya = CharacterLibrary.newLibraryCharacter(name: "Maya", in: context)
        maya.promptFragment = "dark curls"
        maya.loraFilename = "maya.ckpt"
        _ = addAppearance("Party", to: maya, prompt: "red dress")

        let copy = CharacterLibrary.addToProject(maya, project: project, in: context)

        XCTAssertEqual(copy.project?.id, project.id)
        XCTAssertFalse(copy.isInLibrary)
        XCTAssertEqual(copy.libraryCharacterId, maya.id)
        XCTAssertNotEqual(copy.id, maya.id)
        XCTAssertEqual(copy.name, "Maya")
        XCTAssertEqual(copy.promptFragment, "dark curls")
        XCTAssertEqual(copy.loraFilename, "maya.ckpt")
        XCTAssertEqual(copy.sortOrder, 1)
        XCTAssertEqual(copy.appearances.map(\.promptOverride), ["red dress"])
        XCTAssertNotEqual(copy.appearances.first?.id, maya.appearances.first?.id)
        XCTAssertTrue(project.characters.contains { $0.id == copy.id })

        // Editing the copy leaves Character Studio's character alone.
        copy.promptFragment = "story only"
        XCTAssertEqual(maya.promptFragment, "dark curls")
    }

    // MARK: - Updating

    func testUpdateKeepsIdentityAndSceneAppearanceIds() throws {
        let project = makeProject()
        let maya = CharacterLibrary.newLibraryCharacter(name: "Maya", in: context)
        _ = addAppearance("Party", to: maya, prompt: "red dress")
        let copy = CharacterLibrary.addToProject(maya, project: project, in: context)
        let copyID = copy.id
        let partyID = try XCTUnwrap(copy.appearances.first?.id)
        let storyOnly = addAppearance("Story only", to: copy, prompt: "pyjamas")
        copy.promptFragment = "edited in the story"

        maya.name = "Maya R."
        maya.promptFragment = "new look"
        maya.loraFilename = "maya_v2.ckpt"
        maya.appearances.first?.promptOverride = "green dress"
        _ = addAppearance("Rain", to: maya, prompt: "raincoat")

        CharacterLibrary.update(copy, from: maya, in: context)

        XCTAssertEqual(copy.id, copyID)
        XCTAssertEqual(copy.project?.id, project.id)
        XCTAssertFalse(copy.isInLibrary)
        XCTAssertEqual(copy.name, "Maya R.")
        XCTAssertEqual(copy.promptFragment, "new look")
        XCTAssertEqual(copy.loraFilename, "maya_v2.ckpt")
        let party = try XCTUnwrap(copy.appearances.first { $0.name == "Party" })
        XCTAssertEqual(party.id, partyID, "scenes refer to appearances by id")
        XCTAssertEqual(party.promptOverride, "green dress")
        XCTAssertEqual(copy.appearances.first { $0.name == "Rain" }?.promptOverride, "raincoat")
        XCTAssertTrue(copy.appearances.contains { $0.id == storyOnly.id })
        XCTAssertEqual(copy.appearances.count, 3)
    }

    func testSourceFindsLinkedLibraryCharacter() {
        let project = makeProject()
        let maya = CharacterLibrary.newLibraryCharacter(name: "Maya", in: context)
        let copy = CharacterLibrary.addToProject(maya, project: project, in: context)
        let unlinked = makeStoryCharacter("Jack", in: project)
        let library = CharacterLibrary.libraryCharacters(in: context)

        XCTAssertEqual(CharacterLibrary.source(of: copy, in: library)?.id, maya.id)
        XCTAssertNil(CharacterLibrary.source(of: unlinked, in: library))
    }

    // MARK: - Deleting

    func testDeleteKeepsStoryCopiesAndClearsTheirLink() throws {
        let p1 = makeProject("A"), p2 = makeProject("B")
        let maya = CharacterLibrary.newLibraryCharacter(name: "Maya", in: context)
        let c1 = CharacterLibrary.addToProject(maya, project: p1, in: context)
        let c2 = CharacterLibrary.addToProject(maya, project: p2, in: context)
        XCTAssertEqual(Set(CharacterLibrary.linkedCopies(of: maya, in: context).map(\.id)), [c1.id, c2.id])

        CharacterLibrary.delete(maya, in: context)
        try context.save()

        XCTAssertTrue(CharacterLibrary.libraryCharacters(in: context).isEmpty)
        XCTAssertNil(c1.libraryCharacterId)
        XCTAssertNil(c2.libraryCharacterId)
        XCTAssertEqual(p1.characters.count, 1)
        XCTAssertEqual(p2.characters.count, 1)
    }

    func testDeleteIgnoresStoryCharacters() throws {
        let project = makeProject()
        let jack = makeStoryCharacter("Jack", in: project)
        CharacterLibrary.delete(jack, in: context)
        XCTAssertEqual(project.characters.count, 1)
        XCTAssertFalse(jack.isDeleted)
    }

    // MARK: - Backup

    func testBackupKeepsLibraryFlagAndLink() throws {
        let project = makeProject()
        let maya = CharacterLibrary.newLibraryCharacter(name: "Maya", in: context)
        let copy = CharacterLibrary.addToProject(maya, project: project, in: context)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let libraryBackup = try decoder.decode(StoryCharacterBackup.self,
                                               from: encoder.encode(StoryCharacterBackup(from: maya)))
        let storyBackup = try decoder.decode(StoryCharacterBackup.self,
                                             from: encoder.encode(StoryCharacterBackup(from: copy)))

        XCTAssertTrue(libraryBackup.toModel().isInLibrary)
        XCTAssertEqual(storyBackup.toModel().libraryCharacterId, maya.id)
        XCTAssertFalse(storyBackup.toModel().isInLibrary)
    }

    func testOldBackupWithoutLibraryFieldsStillDecodes() throws {
        let project = makeProject()
        let jack = makeStoryCharacter("Jack", in: project)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(StoryCharacterBackup(from: jack))) as? [String: Any])
        json.removeValue(forKey: "isInLibrary")
        json.removeValue(forKey: "libraryCharacterId")
        let data = try JSONSerialization.data(withJSONObject: json)

        let restored = try JSONDecoder().decode(StoryCharacterBackup.self, from: data).toModel()
        XCTAssertFalse(restored.isInLibrary)
        XCTAssertNil(restored.libraryCharacterId)
        XCTAssertEqual(restored.name, "Jack")
    }

    // MARK: - Same name, one Character Studio character

    func testSeedLinksSameNamedCharactersToOneStudioCharacter() throws {
        let p1 = makeProject("A"), p2 = makeProject("B")
        let maya1 = makeStoryCharacter("Maya", in: p1)
        let maya2 = makeStoryCharacter(" maya ", in: p2)
        let jack = makeStoryCharacter("Jack", in: p2)

        XCTAssertEqual(CharacterLibrary.seedIfNeeded(in: context, defaults: defaults), 3)

        let library = CharacterLibrary.libraryCharacters(in: context)
        XCTAssertEqual(library.map(\.name), ["Jack", "Maya"])
        let studioMaya = try XCTUnwrap(library.first { $0.name == "Maya" })
        XCTAssertEqual(maya1.libraryCharacterId, studioMaya.id)
        XCTAssertEqual(maya2.libraryCharacterId, studioMaya.id)
        XCTAssertEqual(jack.libraryCharacterId, library.first { $0.name == "Jack" }?.id)
    }

    func testAddToLibraryLinksToSameNamedStudioCharacter() {
        let project = makeProject()
        let studioMaya = CharacterLibrary.newLibraryCharacter(name: "Maya", in: context)
        studioMaya.promptFragment = "studio look"
        let storyMaya = makeStoryCharacter("MAYA", in: project)

        XCTAssertEqual(CharacterLibrary.sameNamed(as: storyMaya,
                                                  in: CharacterLibrary.libraryCharacters(in: context))?.id,
                       studioMaya.id)
        let result = CharacterLibrary.addToLibrary(storyMaya, in: context)

        XCTAssertEqual(result.id, studioMaya.id)
        XCTAssertEqual(storyMaya.libraryCharacterId, studioMaya.id)
        XCTAssertEqual(CharacterLibrary.libraryCharacters(in: context).count, 1)
        XCTAssertEqual(studioMaya.promptFragment, "studio look", "linking doesn't overwrite Character Studio")
        XCTAssertEqual(storyMaya.promptFragment, "MAYA look", "nor the story")
    }

    // MARK: - Default appearance

    func testUpdateLeavesOneDefaultAppearance() throws {
        let project = makeProject()
        let maya = CharacterLibrary.newLibraryCharacter(name: "Maya", in: context)
        addAppearance("Party", to: maya, prompt: "dress").isDefault = true
        let copy = CharacterLibrary.addToProject(maya, project: project, in: context)
        let pyjamas = addAppearance("Pyjamas", to: copy, prompt: "pyjamas")
        pyjamas.isDefault = true

        CharacterLibrary.update(copy, from: maya, in: context)

        XCTAssertEqual(copy.appearances.filter(\.isDefault).map(\.name), ["Party"])
        XCTAssertEqual(copy.defaultAppearance?.name, "Party")
    }

    func testUpdateKeepsStoryDefaultWhenSourceHasNone() {
        let project = makeProject()
        let maya = CharacterLibrary.newLibraryCharacter(name: "Maya", in: context)
        let copy = CharacterLibrary.addToProject(maya, project: project, in: context)
        addAppearance("Pyjamas", to: copy, prompt: "pyjamas").isDefault = true

        CharacterLibrary.update(copy, from: maya, in: context)

        XCTAssertEqual(copy.appearances.filter(\.isDefault).map(\.name), ["Pyjamas"])
    }

    // MARK: - Backup file

    func testLibraryBackupFileRestoresAndEmptyBackupRestoresNothing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("charlib-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let manager = SwiftDataBackupManager(backupDirectory: dir)
        let maya = CharacterLibrary.newLibraryCharacter(name: "Maya", in: context)
        maya.loraFilename = "maya.ckpt"
        _ = addAppearance("Party", to: maya, prompt: "dress")
        manager.backupCharacterLibrary([maya])

        let fresh = ModelContext(try ModelContainer(
            for: AppSchema.schema,
            configurations: [ModelConfiguration(schema: AppSchema.schema, isStoredInMemoryOnly: true)]))
        XCTAssertEqual(manager.restoreCharacterLibrary(into: fresh, existing: []), 1)
        let restored = try XCTUnwrap(CharacterLibrary.libraryCharacters(in: fresh).first)
        XCTAssertEqual(restored.id, maya.id)
        XCTAssertTrue(restored.isInLibrary)
        XCTAssertNil(restored.project)
        XCTAssertEqual(restored.loraFilename, "maya.ckpt")
        XCTAssertEqual(restored.appearances.map(\.promptOverride), ["dress"])
        // Already there: not restored twice.
        XCTAssertEqual(manager.restoreCharacterLibrary(into: fresh, existing: [restored]), 0)

        // Deleting every character must not leave them in the backup.
        manager.backupCharacterLibrary([])
        let another = ModelContext(try ModelContainer(
            for: AppSchema.schema,
            configurations: [ModelConfiguration(schema: AppSchema.schema, isStoredInMemoryOnly: true)]))
        XCTAssertEqual(manager.restoreCharacterLibrary(into: another, existing: []), 0)
    }

    func testDeleteMessageMentionsStoryCopies() {
        XCTAssertFalse(CharacterStudioView.deleteMessage(name: "Maya", storyCount: 0).contains("keep"))
        XCTAssertTrue(CharacterStudioView.deleteMessage(name: "Maya", storyCount: 1).contains("keeps its own copy"))
        XCTAssertTrue(CharacterStudioView.deleteMessage(name: "Maya", storyCount: 2).contains("2 stories"))
    }
}
