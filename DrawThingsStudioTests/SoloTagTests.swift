import XCTest
import SwiftData
@testable import DrawThingsStudio

/// A scene with exactly one character gets "solo" so the model draws one person.
@MainActor
final class SoloTagTests: XCTestCase {

    private var container: ModelContainer!
    private var ctx: ModelContext!
    private var project: StoryProject!
    private var scene: StoryScene!

    override func setUpWithError() throws {
        container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        ctx = ModelContext(container)
        project = StoryProject(name: "P", baseModelName: "m.ckpt")
        project.artStyle = "comic style"
        ctx.insert(project)
        scene = StoryScene(title: "S", sceneDescription: "a shop", sortOrder: 0)
        ctx.insert(scene)
    }

    private func makeCharacter(_ name: String) -> StoryCharacter {
        let c = StoryCharacter(name: name)
        c.promptFragment = "\(name.lowercased()) fragment"
        ctx.insert(c)
        return c
    }

    private func place(_ character: StoryCharacter) {
        let p = SceneCharacterPresence(characterId: character.id)
        ctx.insert(p)
        p.scene = scene
        scene.characterPresences.append(p)
    }

    private func prompt(_ characters: [StoryCharacter]) -> String {
        PromptAssembler.assemble(scene: scene, project: project, characters: characters, settings: []).positivePrompt
    }

    func testOneCharacterAddsSoloAfterArtStyle() {
        let jack = makeCharacter("Jack")
        place(jack)
        XCTAssertTrue(prompt([jack]).hasPrefix("comic style, solo, "), prompt([jack]))
    }

    func testOneCharacterWithoutArtStyleStartsWithSolo() {
        project.artStyle = nil
        let jack = makeCharacter("Jack")
        place(jack)
        XCTAssertTrue(prompt([jack]).hasPrefix("solo, "), prompt([jack]))
    }

    func testTwoCharactersGetNoSolo() {
        let jack = makeCharacter("Jack"), alex = makeCharacter("Alex")
        place(jack); place(alex)
        XCTAssertFalse(words(prompt([jack, alex])).contains("solo"))
    }

    func testNoCharactersGetNoSolo() {
        XCTAssertFalse(words(prompt([])).contains("solo"))
    }

    func testPresenceOfDeletedCharacterIsNotCounted() {
        let jack = makeCharacter("Jack"), ghost = makeCharacter("Ghost")
        place(jack); place(ghost)
        // Ghost is no longer in the project: only Jack resolves, so the scene is solo.
        XCTAssertTrue(prompt([jack]).hasPrefix("comic style, solo, "), prompt([jack]))
    }

    func testExistingSoloIsNotDuplicated() {
        scene.promptSuffix = "1boy, solo"
        let jack = makeCharacter("Jack")
        place(jack)
        XCTAssertEqual(words(prompt([jack])).filter { $0 == "solo" }.count, 1)
    }

    func testWordContainingSoloStillGetsTag() {
        scene.promptSuffix = "soloist on stage"
        let jack = makeCharacter("Jack")
        place(jack)
        XCTAssertTrue(prompt([jack]).hasPrefix("comic style, solo, "), prompt([jack]))
    }

    func testSoloFocusTagStillGetsSolo() {
        scene.promptSuffix = "solo_focus"
        let jack = makeCharacter("Jack")
        place(jack)
        XCTAssertTrue(prompt([jack]).hasPrefix("comic style, solo, "), prompt([jack]))
    }

    func testPromptOverrideIsLeftAlone() {
        scene.promptOverride = "custom prompt"
        let jack = makeCharacter("Jack")
        place(jack)
        XCTAssertEqual(prompt([jack]), "custom prompt")
    }

    private func words(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
}
