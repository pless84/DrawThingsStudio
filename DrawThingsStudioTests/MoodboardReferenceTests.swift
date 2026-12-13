import XCTest
import AppKit
import SwiftData
import DrawThingsClient
@testable import DrawThingsStudio

/// Character, appearance and setting reference images must reach Draw Things as the moodboard
/// ("shuffle" hint), with their weights, and must never be written into saved configs.
final class MoodboardReferenceTests: XCTestCase {

    private func pngData(width: Int, height: Int) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    // MARK: - Story Studio

    @MainActor
    func testSceneConfigCarriesCharacterAndSettingReferences() throws {
        let container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(container)
        let project = StoryProject(name: "P"); ctx.insert(project)
        let character = StoryCharacter(name: "Jack", moodboardWeight: 0.8); ctx.insert(character)
        let setting = StorySetting(name: "Lodge"); ctx.insert(setting)
        let scene = StoryScene(title: "S", sceneDescription: "arrival", settingId: setting.id, sortOrder: 0); ctx.insert(scene)
        let presence = SceneCharacterPresence(characterId: character.id); ctx.insert(presence)
        presence.scene = scene
        scene.characterPresences.append(presence)

        let characterRef = try pngData(width: 8, height: 8)
        let settingRef = try pngData(width: 16, height: 8)

        func moodboard() -> [DrawThingsGenerationConfig.MoodboardReference] {
            PromptAssembler.assemble(scene: scene, project: project, characters: [character], settings: [setting])
                .toGenerationConfig(project: project, scene: scene).moodboard
        }

        XCTAssertTrue(moodboard().isEmpty, "no reference images, no moodboard")

        character.primaryReferenceImageData = characterRef
        setting.referenceImageData = settingRef
        let refs = moodboard()
        XCTAssertEqual(refs.map(\.imageData), [characterRef, settingRef])
        XCTAssertEqual(refs.map(\.weight), [0.8, 0.5])
    }

    // MARK: - Saved configs

    func testMoodboardIsNotEncodedAndDecodesEmpty() throws {
        var config = DrawThingsGenerationConfig()
        config.moodboard = [.init(imageData: try pngData(width: 4, height: 4), weight: 1)]
        let data = try JSONEncoder().encode(config)
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(dict["moodboard"])
        XCTAssertNotNil(dict["clipSkip"] ?? dict["width"], "the other fields are still encoded")
        XCTAssertTrue(try JSONDecoder().decode(DrawThingsGenerationConfig.self, from: data).moodboard.isEmpty)
    }

    // MARK: - gRPC

    func testHintsAreOneShuffleHintWithWeights() throws {
        let refs: [DrawThingsGenerationConfig.MoodboardReference] = [
            .init(imageData: try pngData(width: 8, height: 8), weight: 0.8),
            .init(imageData: Data("not an image".utf8), weight: 1.0),
            .init(imageData: try pngData(width: 16, height: 8), weight: 0.5)
        ]
        let hints = try DrawThingsGRPCClient.moodboardHints(refs)
        XCTAssertEqual(hints.count, 1)
        XCTAssertEqual(hints[0].hintType, "shuffle")
        XCTAssertEqual(hints[0].tensors.map(\.weight), [0.8, 0.5], "unreadable images are skipped")
        XCTAssertTrue(hints[0].tensors.allSatisfy { !$0.tensor.isEmpty })
    }

    func testNoReferencesSendNoHint() throws {
        XCTAssertTrue(try DrawThingsGRPCClient.moodboardHints([]).isEmpty)
    }

    func testLargeReferencesAreScaledToMaxSideInPixels() throws {
        let big = try XCTUnwrap(NSImage(data: try pngData(width: 3000, height: 1500)))
        let scaled = DrawThingsGRPCClient.scaledForMoodboard(big)
        let cg = try XCTUnwrap(scaled.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(cg.width, 1024)
        XCTAssertEqual(cg.height, 512)

        let small = try XCTUnwrap(NSImage(data: try pngData(width: 500, height: 300)))
        XCTAssertTrue(DrawThingsGRPCClient.scaledForMoodboard(small) === small)
    }
}
