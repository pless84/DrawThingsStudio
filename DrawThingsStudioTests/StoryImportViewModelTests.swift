import XCTest
@testable import DrawThingsStudio

@MainActor
final class StoryImportViewModelTests: XCTestCase {

    private func makeVM() -> (StoryImportViewModel, ImportDraft) {
        let mira = DraftCharacter(name: "Mira", promptFragment: "red hair")
        let tomas = DraftCharacter(name: "Tomas", promptFragment: "tall")
        let cafe = DraftSetting(name: "Cafe", promptFragment: "cozy cafe")
        let panel = DraftPanel(action: "Mira talks",
                               dialogue: [DraftDialogue(speaker: "mira", text: "Hi", kind: "speech"),
                                          DraftDialogue(speaker: "Tomas", text: "Yo", kind: "speech")],
                               narration: nil, characters: ["Mira", "Tomas"], setting: "cafe",
                               cameraAngle: nil, mood: nil, size: "full")
        let chapter = DraftChapter(title: "One", sourceText: "x", panels: [panel])
        let draft = ImportDraft(characters: [mira, tomas], settings: [cafe], chapters: [chapter])
        let vm = StoryImportViewModel(llmFactory: { fatalError("unused") })
        vm.phase = .review(draft)
        return (vm, draft)
    }

    func testRenameCharacterRewritesPanelReferences() {
        let (vm, d) = makeVM()
        vm.renameCharacter(id: d.characters[0].id, to: "  Captain Vex ")
        let out = vm.draft!
        XCTAssertEqual(out.characters[0].name, "Captain Vex")
        let panel = out.chapters[0].panels[0]
        XCTAssertEqual(panel.characters, ["Captain Vex", "Tomas"])
        XCTAssertEqual(panel.dialogue[0].speaker, "Captain Vex")
        XCTAssertEqual(panel.dialogue[1].speaker, "Tomas")
    }

    func testRenameSettingRewritesPanelSetting() {
        let (vm, d) = makeVM()
        vm.renameSetting(id: d.settings[0].id, to: "Night Cafe")
        XCTAssertEqual(vm.draft!.settings[0].name, "Night Cafe")
        XCTAssertEqual(vm.draft!.chapters[0].panels[0].setting, "Night Cafe")
    }

    func testDeleteCharacterRemovesFromPanels() {
        let (vm, d) = makeVM()
        vm.deleteCharacter(id: d.characters[0].id)
        let out = vm.draft!
        XCTAssertEqual(out.characters.map(\.name), ["Tomas"])
        XCTAssertEqual(out.chapters[0].panels[0].characters, ["Tomas"])
        XCTAssertEqual(out.chapters[0].panels[0].dialogue.count, 2)
    }
}
