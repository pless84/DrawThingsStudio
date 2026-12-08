import XCTest
import SwiftData
import DrawThingsClient
@testable import DrawThingsStudio

/// CLIP Skip must reach Draw Things on both transports, come from the project in Story Studio,
/// and be read back from image metadata.
final class ClipSkipTests: XCTestCase {

    // MARK: - Transports

    func testHTTPBodyIncludesClipSkipOnlyWhenSet() {
        var config = DrawThingsGenerationConfig()
        XCTAssertNil(config.toRequestBody(prompt: "p")["clip_skip"])
        config.clipSkip = 2
        XCTAssertEqual(config.toRequestBody(prompt: "p")["clip_skip"] as? Int, 2)
    }

    func testGRPCConfigurationCarriesClipSkip() {
        let client = DrawThingsGRPCClient()
        var config = DrawThingsGenerationConfig(model: "arthemycomics_v80_f16.ckpt")
        XCTAssertEqual(client.convertConfig(config).clipSkip, 1, "nil sends Draw Things' default")
        config.clipSkip = 2
        XCTAssertEqual(client.convertConfig(config).clipSkip, 2)
    }

    // MARK: - Saved sidecars

    func testSidecarWithoutClipSkipStillDecodes() throws {
        let old = try JSONEncoder().encode(DrawThingsGenerationConfig())
        var dict = try XCTUnwrap(JSONSerialization.jsonObject(with: old) as? [String: Any])
        dict.removeValue(forKey: "clipSkip")
        let data = try JSONSerialization.data(withJSONObject: dict)
        let decoded = try JSONDecoder().decode(DrawThingsGenerationConfig.self, from: data)
        XCTAssertNil(decoded.clipSkip)
    }

    func testClipSkipRoundTripsThroughCodable() throws {
        var config = DrawThingsGenerationConfig()
        config.clipSkip = 2
        let decoded = try JSONDecoder().decode(DrawThingsGenerationConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded.clipSkip, 2)
    }

    // MARK: - Story Studio

    @MainActor
    func testSceneAndCharacterReferenceUseProjectClipSkip() throws {
        let container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(container)
        let project = StoryProject(name: "P", baseModelName: "arthemycomics_v80_f16.ckpt"); ctx.insert(project)
        let scene = StoryScene(title: "S", sceneDescription: "a shop", sortOrder: 0); ctx.insert(scene)
        let character = StoryCharacter(name: "Jack"); ctx.insert(character)

        func sceneConfig() -> DrawThingsGenerationConfig {
            PromptAssembler.assemble(scene: scene, project: project, characters: [character], settings: [])
                .toGenerationConfig(project: project, scene: scene)
        }

        XCTAssertNil(sceneConfig().clipSkip)
        XCTAssertNil(CharacterReference.config(for: character, project: project).clipSkip)

        project.baseClipSkip = 2
        XCTAssertEqual(sceneConfig().clipSkip, 2)
        XCTAssertEqual(CharacterReference.config(for: character, project: project).clipSkip, 2)
    }

    // MARK: - Presets

    @MainActor
    func testLoadingPresetAppliesClipSkip() {
        let vm = ImageGenerationViewModel()
        let preset = ModelConfig(name: "SDXL", modelName: "arthemycomics_v80_f16.ckpt", clipSkip: 2)
        vm.loadPreset(preset)
        XCTAssertEqual(vm.config.clipSkip, 2)
        vm.loadPreset(ModelConfig(name: "Flux", modelName: "flux.ckpt"))
        XCTAssertNil(vm.config.clipSkip, "a preset without CLIP Skip resets it")
    }

    // MARK: - Metadata

    func testA1111ParametersClipSkip() throws {
        let text = "a man\nNegative prompt: blurry\nSteps: 28, Sampler: Euler a, CFG scale: 6, Seed: 1, Size: 1024x1024, Clip skip: 2"
        let meta = try XCTUnwrap(PNGMetadataParser.parseA1111(text) as PNGMetadata?)
        XCTAssertEqual(meta.clipSkip, 2)
    }

    func testDrawThingsJSONClipSkip() throws {
        let short = try XCTUnwrap(PNGMetadataParser.parseDrawThingsJSONPublic(#"{"c":"a man","steps":28,"clip_skip":2}"#))
        XCTAssertEqual(short.clipSkip, 2)
        let v2 = try XCTUnwrap(PNGMetadataParser.parseDrawThingsJSONPublic(#"{"c":"a man","steps":28,"v2":{"clipSkip":3}}"#))
        XCTAssertEqual(v2.clipSkip, 3)
    }
}

/// Out-of-range values (from metadata, presets or workflow files) must be clamped, never trap.
final class ClipSkipRangeTests: XCTestCase {
    func testOutOfRangeValuesAreClampedWhenSent() {
        let client = DrawThingsGRPCClient()
        for (input, expected) in [(Int.max, 12), (99_999_999_999, 12), (13, 12), (0, 1), (-1, 1), (Int.min, 1), (2, 2)] {
            var config = DrawThingsGenerationConfig()
            config.clipSkip = input
            XCTAssertEqual(client.convertConfig(config).clipSkip, Int32(expected), "gRPC \(input)")
            XCTAssertEqual(config.toRequestBody(prompt: "p")["clip_skip"] as? Int, expected, "HTTP \(input)")
        }
    }

    func testMetadataIgnoresOutOfRangeClipSkip() throws {
        let a1111 = PNGMetadataParser.parseA1111("a\nSteps: 20, Clip skip: 99999999999999999999")
        XCTAssertNil(a1111.clipSkip)
        let json = try XCTUnwrap(PNGMetadataParser.parseDrawThingsJSONPublic(#"{"c":"a","steps":20,"clip_skip":-5,"v2":{"clipSkip":4000000000}}"#))
        XCTAssertNil(json.clipSkip)
    }
}
