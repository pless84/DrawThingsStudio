import XCTest
import SwiftData
@testable import DrawThingsStudio

final class PanelSizingTests: XCTestCase {
    private func makeProject() -> StoryProject {
        let p = StoryProject(name: "T", outputWidth: 1024, outputHeight: 1024)
        p.comicPageSize = "usComic"
        return p
    }

    func testWideHintIs2_5to1() {
        let d = PanelSizing.dimensions(forHint: "wide", project: makeProject())
        XCTAssertEqual(d.width, 1024)
        XCTAssertEqual(d.height % 64, 0)
        XCTAssertTrue((384...448).contains(d.height))
    }

    func testQuarterIsSquare() {
        let d = PanelSizing.dimensions(forHint: "quarter", project: makeProject())
        XCTAssertEqual(d.width, 1024); XCTAssertEqual(d.height, 1024)
    }

    func testHalfIs4to3() {
        let d = PanelSizing.dimensions(forHint: "half", project: makeProject())
        XCTAssertEqual(d.width, 1024); XCTAssertEqual(d.height, 768)
    }

    func testFullUsesPageAspect() {
        let d = PanelSizing.dimensions(forHint: "full", project: makeProject())
        XCTAssertEqual(d.height, 1024)
        XCTAssertEqual(d.width % 64, 0)
        XCTAssertEqual(Double(d.width), 1024 * (6.625 / 10.25), accuracy: 64)
    }

    func testNilHintIsFull() {
        let p = makeProject()
        let n = PanelSizing.dimensions(forHint: nil, project: p)
        let f = PanelSizing.dimensions(forHint: "full", project: p)
        XCTAssertEqual(n.width, f.width); XCTAssertEqual(n.height, f.height)
    }

    func testA4PageInches() {
        let p = makeProject(); p.comicPageSize = "a4"
        XCTAssertEqual(PanelSizing.pageInches(for: p).width, 8.27, accuracy: 0.001)
    }

    func testSceneOverrideWins() throws {
        let container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(container)
        let p = makeProject(); ctx.insert(p)
        let scene = StoryScene(title: "S"); ctx.insert(scene)
        scene.panelSizeHint = "wide"
        let assembled = PromptAssembler.assemble(scene: scene, project: p, characters: [], settings: [])
        var cfg = assembled.toGenerationConfig(project: p, scene: scene)
        XCTAssertEqual(cfg.width, 1024); XCTAssertTrue((384...448).contains(cfg.height))
        scene.widthOverride = 512
        cfg = assembled.toGenerationConfig(project: p, scene: scene)
        XCTAssertEqual(cfg.width, 512)
        XCTAssertEqual(cfg.height, 1024) // project output for the unset side
    }

    func testNilHintSceneKeepsProjectOutputSize() throws {
        let container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(container)
        let p = makeProject(); ctx.insert(p)
        let scene = StoryScene(title: "S"); ctx.insert(scene)
        let assembled = PromptAssembler.assemble(scene: scene, project: p, characters: [], settings: [])
        let cfg = assembled.toGenerationConfig(project: p, scene: scene)
        XCTAssertEqual(cfg.width, 1024); XCTAssertEqual(cfg.height, 1024)
    }
}
