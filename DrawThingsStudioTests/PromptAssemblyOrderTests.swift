import XCTest
import SwiftData
@testable import DrawThingsStudio

/// Prompt order, expressions bound to their character, outfit repeats, and the
/// moodboard and LoRA weights for panels with characters.
@MainActor
final class PromptAssemblyOrderTests: XCTestCase {

    private var container: ModelContainer!
    private var ctx: ModelContext!
    private var project: StoryProject!
    private var scene: StoryScene!

    override func setUpWithError() throws {
        container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        ctx = ModelContext(container)
        project = StoryProject(name: "P", baseModelName: "m.ckpt")
        project.artStyle = "painterly"
        ctx.insert(project)
        scene = StoryScene(title: "S", sceneDescription: "", sortOrder: 0)
        ctx.insert(scene)
    }

    private func makeCharacter(_ fragment: String, clothing: String? = nil, lora: String? = nil,
                               loraWeight: Double? = nil, reference: Bool = false) -> StoryCharacter {
        let c = StoryCharacter(name: fragment)
        ctx.insert(c)
        c.promptFragment = fragment
        c.clothingDefault = clothing
        c.loraFilename = lora
        c.loraWeight = loraWeight
        if reference { c.primaryReferenceImageData = Data([1, 2, 3]) }
        return c
    }

    private func place(_ character: StoryCharacter, expression: String? = nil) {
        let p = SceneCharacterPresence(characterId: character.id)
        ctx.insert(p)
        p.expressionOverride = expression
        p.scene = scene
        scene.characterPresences.append(p)
    }

    private func assemble(_ characters: [StoryCharacter], settings: [StorySetting] = []) -> AssembledPrompt {
        PromptAssembler.assemble(scene: scene, project: project, characters: characters, settings: settings)
    }

    func testCharactersThenActionThenSetting() {
        let setting = StorySetting(name: "Lodge", promptFragment: "timber lodge")
        ctx.insert(setting)
        scene.settingId = setting.id
        scene.actionDescription = "she bumps into him"
        scene.mood = "tense"
        let jack = makeCharacter("muscular man"), sofie = makeCharacter("blonde woman")
        place(jack); place(sofie)

        XCTAssertEqual(assemble([jack, sofie], settings: [setting]).positivePrompt,
                       "painterly, muscular man, blonde woman, she bumps into him, timber lodge, tense mood")
    }

    func testExpressionIsPhrasedOnItsCharacter() {
        let jack = makeCharacter("muscular man"), sofie = makeCharacter("blonde woman")
        place(jack, expression: "protective"); place(sofie, expression: "angry")

        let prompt = assemble([jack, sofie]).positivePrompt
        XCTAssertTrue(prompt.contains("muscular man, with a protective expression, blonde woman, with an angry expression"), prompt)
    }

    func testExpressionPhraseKeepsWrittenPhrases() {
        XCTAssertEqual(PromptAssembler.expressionPhrase("with a faint smile"), "with a faint smile")
        XCTAssertEqual(PromptAssembler.expressionPhrase("worried expression"), "with worried expression")
        XCTAssertEqual(PromptAssembler.expressionPhrase(" Surprised "), "with a surprised expression")
    }

    func testOutfitAlreadyInDescriptionIsNotRepeated() {
        let jack = makeCharacter("man, charcoal grey t-shirt, bare forearms, dark jeans, work boots",
                                 clothing: "Charcoal grey t-shirt, dark jeans, work boots")
        let sofie = makeCharacter("woman, cream sweater", clothing: "Cream sweater, black ski pants")
        place(jack); place(sofie)

        let prompt = assemble([jack, sofie]).positivePrompt
        XCTAssertEqual(prompt.lowercased().components(separatedBy: "dark jeans").count - 1, 1, prompt)
        XCTAssertTrue(prompt.contains("work boots, woman, cream sweater, black ski pants"), prompt)
    }

    func testCharacterWithLoRASendsNoReference() {
        let jack = makeCharacter("man", lora: "jack.ckpt", reference: true)
        let extra = makeCharacter("waiter", reference: true)
        place(jack); place(extra)

        XCTAssertEqual(assemble([jack, extra]).moodboardReferences.map(\.weight),
                       [PromptAssembler.defaultCharacterMoodboardWeight])
    }

    func testNewCharactersDefaultToHalfMoodboardWeight() {
        let extra = makeCharacter("waiter", reference: true)
        XCTAssertNil(extra.moodboardWeight)
        place(extra)
        XCTAssertEqual(assemble([extra]).moodboardReferences.map(\.weight), [0.5])
    }

    func testOneLoRAKeepsFullWeight() {
        let jack = makeCharacter("man", lora: "jack.ckpt")
        place(jack)
        XCTAssertEqual(assemble([jack]).loras.map(\.weight), [1.0])
    }

    func testTwoLoRAsKeepFullOrSetWeights() {
        let jack = makeCharacter("man", lora: "jack.ckpt")
        let sofie = makeCharacter("woman", lora: "sofie.ckpt", loraWeight: 0.9)
        place(jack); place(sofie)

        let loras = assemble([jack, sofie]).loras
        XCTAssertEqual(loras.map(\.file), ["jack.ckpt", "sofie.ckpt"])
        XCTAssertEqual(loras.map(\.weight), [1.0, 0.9])
    }
}
