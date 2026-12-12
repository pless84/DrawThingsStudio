import XCTest
import SwiftData
@testable import DrawThingsStudio

/// A character made with New Character in a story goes into Character Studio when its editor closes.
@MainActor
final class NewStoryCharacterLibraryTests: XCTestCase {

    private var container: ModelContainer!
    private var vm: StoryStudioViewModel!
    private var project: StoryProject!

    override func setUpWithError() throws {
        let config = ModelConfiguration(schema: AppSchema.schema, isStoredInMemoryOnly: true)
        container = try ModelContainer(for: AppSchema.schema, configurations: [config])
        project = StoryProject(name: "P")
        container.mainContext.insert(project)
        vm = StoryStudioViewModel()
        vm.setModelContext(container.mainContext)
        vm.selectProject(project)
    }

    override func tearDownWithError() throws {
        vm = nil
        project = nil
        container = nil
    }

    private var library: [StoryCharacter] { CharacterLibrary.libraryCharacters(in: container.mainContext) }

    private func makeNewCharacter() throws -> StoryCharacter {
        vm.newStoryCharacter(in: project)
        XCTAssertTrue(vm.showingCharacterEditor)
        return try XCTUnwrap(vm.editingCharacter)
    }

    func testNamedNewCharacterGoesIntoCharacterStudioWhenTheEditorCloses() throws {
        let character = try makeNewCharacter()
        XCTAssertEqual(character.project?.id, project.id)
        XCTAssertTrue(library.isEmpty, "nothing is added before the editor closes")

        character.name = "Haile"
        character.promptFragment = "tall, braids"
        vm.characterEditorDidClose()

        let copy = try XCTUnwrap(library.first)
        XCTAssertEqual(library.count, 1)
        XCTAssertEqual(copy.name, "Haile")
        XCTAssertEqual(copy.promptFragment, "tall, braids")
        XCTAssertEqual(character.libraryCharacterId, copy.id)
        XCTAssertEqual(project.characters.count, 1)
    }

    func testUnnamedNewCharacterStaysOutOfCharacterStudio() throws {
        _ = try makeNewCharacter()
        vm.characterEditorDidClose()
        XCTAssertTrue(library.isEmpty)

        let blank = try makeNewCharacter()
        blank.name = "  "
        vm.characterEditorDidClose()
        XCTAssertTrue(library.isEmpty)
    }

    func testNewCharacterIsLinkedToTheSameNamedCharacterStudioCharacter() throws {
        let existing = CharacterLibrary.newLibraryCharacter(name: "Jade", in: container.mainContext)
        let character = try makeNewCharacter()
        character.name = "jade"
        vm.characterEditorDidClose()
        XCTAssertEqual(library.map(\.id), [existing.id])
        XCTAssertEqual(character.libraryCharacterId, existing.id)
    }

    func testEditingAnExistingCharacterDoesNotAddIt() throws {
        let character = try makeNewCharacter()
        vm.characterEditorDidClose()   // still "New Character": left out
        character.name = "Later"
        vm.editingCharacter = character
        vm.showingCharacterEditor = true
        vm.characterEditorDidClose()
        XCTAssertTrue(library.isEmpty, "only a character just made with New Character is added")
    }
}
