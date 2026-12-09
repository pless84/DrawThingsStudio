import XCTest
import AppKit
@testable import DrawThingsStudio

private final class PreviewProvider: DrawThingsProvider {
    var transport: DrawThingsTransport { .http }
    var connected = true
    var failure: Error?
    var failFor: Set<String> = []
    var gated = false
    private var gates: [CheckedContinuation<Void, Never>] = []
    var waiting: Int { gates.count }
    func release() { if !gates.isEmpty { gates.removeFirst().resume() } }
    var prompts: [String] = []
    var configs: [DrawThingsGenerationConfig] = []

    func checkConnection() async -> Bool { connected }
    func generateImage(prompt: String, sourceImage: NSImage?, mask: NSImage?,
                       config: DrawThingsGenerationConfig,
                       onProgress: ((GenerationProgress) -> Void)?) async throws -> [NSImage] {
        prompts.append(prompt)
        configs.append(config)
        if gated { await withCheckedContinuation { gates.append($0) } }
        if let failure { throw failure }
        if let file = config.loras.first?.file, failFor.contains(file) { throw DrawThingsError.invalidResponse }
        return [makeImage(width: 832, height: 1216)]
    }
    func fetchModels() async throws -> [DrawThingsModel] { [] }
    func fetchLoRAs() async throws -> [DrawThingsLoRA] { [] }
}

private func makeImage(width: Int, height: Int) -> NSImage {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.red.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    NSGraphicsContext.restoreGraphicsState()
    let image = NSImage(size: NSSize(width: width, height: height))
    image.addRepresentation(rep)
    return image
}

@MainActor
final class LoRAThumbnailTests: XCTestCase {

    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lorathumbs-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func baseConfig(model: String = "arthemycomics_v80_f16.ckpt") -> DrawThingsGenerationConfig {
        var c = DrawThingsGenerationConfig()
        c.model = model
        c.width = 1216
        c.height = 832
        c.sampler = "Euler A"
        c.steps = 28
        c.loras = [.init(file: "other_lora.ckpt", weight: 0.5)]
        c.seed = 7
        c.batchCount = 4
        return c
    }

    // MARK: - Store

    func testFileNameCannotEscapeTheFolder() {
        XCTAssertEqual(LoRAThumbnailStore.fileName(for: "sf_mara_lora_f16.ckpt"), "sf_mara_lora_f16.ckpt.png")
        XCTAssertEqual(LoRAThumbnailStore.fileName(for: "../a/b:c.ckpt"), ".._a_b_c.ckpt.png")
    }

    func testSaveScalesDownAndLoadsAgain() throws {
        let store = LoRAThumbnailStore(directory: dir)
        XCTAssertNil(store.image(for: "maya.ckpt"))
        let before = store.revision

        try store.save(makeImage(width: 832, height: 1216), for: "maya.ckpt")

        XCTAssertGreaterThan(store.revision, before)
        XCTAssertTrue(store.hasThumbnail(for: "maya.ckpt"))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: store.url(for: "maya.ckpt"))))
        XCTAssertEqual(rep.pixelsHigh, 384)
        XCTAssertEqual(rep.pixelsWide, 263)
        // A fresh store reads it from disk.
        XCTAssertTrue(LoRAThumbnailStore(directory: dir).hasThumbnail(for: "maya.ckpt"))

        store.remove(for: "maya.ckpt")
        XCTAssertFalse(store.hasThumbnail(for: "maya.ckpt"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url(for: "maya.ckpt").path))
    }

    func testSmallImageIsNotEnlarged() throws {
        let store = LoRAThumbnailStore(directory: dir)
        try store.save(makeImage(width: 100, height: 150), for: "small.ckpt")
        let rep = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: store.url(for: "small.ckpt"))))
        XCTAssertEqual(rep.pixelsWide, 100)
        XCTAssertEqual(rep.pixelsHigh, 150)
    }

    // MARK: - Request

    func testPromptHasTriggerThenSubjectElseName() {
        XCTAssertEqual(LoRAPreview.prompt(style: "comic style", triggerWord: "sfmara", subject: "young woman, dark curls",
                                          displayName: "sf mara"),
                       "comic style, \(LoRAPreview.framing), sfmara, young woman, dark curls")
        XCTAssertEqual(LoRAPreview.prompt(style: "", triggerWord: "sfmara", subject: nil, displayName: "sf mara"),
                       "\(LoRAPreview.framing), sfmara")
        // Not repeated when the description already has it.
        XCTAssertEqual(LoRAPreview.prompt(style: "", triggerWord: "amjack", subject: "AMJACK, 42 years old",
                                          displayName: "am jack"),
                       "\(LoRAPreview.framing), AMJACK, 42 years old")
        XCTAssertEqual(LoRAPreview.prompt(style: "", triggerWord: " ", subject: "amjack, 42 years old",
                                          displayName: "am jack"),
                       "\(LoRAPreview.framing), amjack, 42 years old")
        XCTAssertEqual(LoRAPreview.prompt(style: "  ", triggerWord: nil, subject: nil, displayName: "am jack"),
                       "\(LoRAPreview.framing), am jack")
    }

    func testConfigUsesOnlyThisLoRAInAPortraitFrame() {
        let config = LoRAPreview.config(loraFile: "sf_mara_lora_f16.ckpt", weight: 0.8, base: baseConfig())
        XCTAssertEqual(config.loras.map(\.file), ["sf_mara_lora_f16.ckpt"])
        XCTAssertEqual(config.loras.first?.weight, 0.8)
        XCTAssertEqual(config.seed, LoRAPreview.seed)
        XCTAssertEqual(config.batchCount, 1)
        XCTAssertEqual(config.batchSize, 1)
        XCTAssertEqual(config.model, "arthemycomics_v80_f16.ckpt")
        XCTAssertEqual(config.sampler, "Euler A")
        XCTAssertEqual(config.steps, 28)
        XCTAssertEqual(config.width, 832)
        XCTAssertEqual(config.height, 1216)
    }

    func testConfigCapsHugeOutputs() {
        var base = baseConfig()
        base.width = 4096
        base.height = 4096
        let config = LoRAPreview.config(loraFile: "a.ckpt", weight: 1, base: base)
        XCTAssertLessThanOrEqual(config.width * config.height, 1024 * 1536)
        XCTAssertEqual(config.width % 64, 0)
        XCTAssertEqual(config.height % 64, 0)
    }

    func testBaseConfigFromStory() {
        let project = StoryProject(name: "P")
        project.baseModelName = "arthemycomics_v80_f16.ckpt"
        project.baseSampler = "Euler A"
        project.baseSteps = 28
        project.baseClipSkip = 2
        project.baseNegativePrompt = "lowres"
        let config = LoRAPreview.baseConfig(project: project)
        XCTAssertEqual(config.model, "arthemycomics_v80_f16.ckpt")
        XCTAssertEqual(config.sampler, "Euler A")
        XCTAssertEqual(config.steps, 28)
        XCTAssertEqual(config.clipSkip, 2)
        XCTAssertEqual(config.negativePrompt, "lowres")
        XCTAssertTrue(config.loras.isEmpty)
    }

    // MARK: - Trigger words

    func testMetadataReadsDrawThingsLoRAJSON() throws {
        let json = """
        [{"file":"sf_mara_lora_f16.ckpt","name":"sf_mara","prefix":"sfmara","version":"sdxl_base_v0.9"},
         {"file":"am_jack_lora_f16.ckpt","name":"am_jack","prefix":""},
         {"name":"no file"}]
        """
        let meta = try XCTUnwrap(DrawThingsLoRA.metadata(fromJSON: Data(json.utf8)))
        XCTAssertEqual(meta.count, 2)
        XCTAssertEqual(meta["sf_mara_lora_f16.ckpt"]?.triggerWord, "sfmara")
        XCTAssertEqual(meta["sf_mara_lora_f16.ckpt"]?.name, "sf_mara")
        XCTAssertNil(meta["am_jack_lora_f16.ckpt"]?.triggerWord)
        XCTAssertNil(DrawThingsLoRA.metadata(fromJSON: Data([0, 1, 2, 3])))
    }

    func testMergingFillsTriggerWordsAndAddsMissing() {
        let loras = [DrawThingsLoRA(filename: "sf_mara_lora_f16.ckpt"), DrawThingsLoRA(filename: "x.ckpt")]
        let merged = DrawThingsLoRA.merging(loras, metadata: [
            "sf_mara_lora_f16.ckpt": ("sf_mara", "sfmara"),
            "doreen_v3_lora_f16.ckpt": ("doreen_v3", "amdoreen"),
        ])
        XCTAssertEqual(merged.map(\.filename), ["sf_mara_lora_f16.ckpt", "x.ckpt", "doreen_v3_lora_f16.ckpt"])
        XCTAssertEqual(merged[0].triggerWord, "sfmara")
        XCTAssertEqual(merged[0].name, "sf_mara")
        XCTAssertNil(merged[1].triggerWord)
        XCTAssertEqual(merged[2].triggerWord, "amdoreen")
    }

    // MARK: - Generator

    func testGeneratorSavesThePreview() async throws {
        let store = LoRAThumbnailStore(directory: dir)
        let provider = PreviewProvider()
        let generator = LoRAPreviewGenerator(store: store, makeClient: { provider })

        generator.generate(loraFile: "sf_mara_lora_f16.ckpt", weight: 0.9, triggerWord: "sfmara",
                           subject: "Maya", style: "comic style", base: baseConfig())
        XCTAssertEqual(generator.generatingFile, "sf_mara_lora_f16.ckpt")
        // A second request while one runs is ignored.
        generator.generate(loraFile: "other.ckpt", weight: 1, triggerWord: nil, subject: nil,
                           style: "", base: baseConfig())
        await generator.waitForCompletion()

        XCTAssertNil(generator.generatingFile)
        XCTAssertTrue(store.hasThumbnail(for: "sf_mara_lora_f16.ckpt"))
        XCTAssertFalse(store.hasThumbnail(for: "other.ckpt"))
        XCTAssertEqual(provider.prompts, ["comic style, \(LoRAPreview.framing), sfmara, Maya"])
        XCTAssertEqual(provider.configs.first?.loras.map(\.file), ["sf_mara_lora_f16.ckpt"])
        XCTAssertNil(generator.errors["sf_mara_lora_f16.ckpt"])
    }

    func testGeneratorReportsFailures() async {
        let store = LoRAThumbnailStore(directory: dir)
        let provider = PreviewProvider()
        provider.connected = false
        let generator = LoRAPreviewGenerator(store: store, makeClient: { provider })

        generator.generate(loraFile: "a.ckpt", weight: 1, triggerWord: nil, subject: nil, style: "",
                           base: baseConfig())
        await generator.waitForCompletion()
        XCTAssertNotNil(generator.errors["a.ckpt"])
        XCTAssertFalse(store.hasThumbnail(for: "a.ckpt"))
        XCTAssertTrue(provider.prompts.isEmpty)

        generator.generate(loraFile: "b.ckpt", weight: 1, triggerWord: nil, subject: nil, style: "",
                           base: baseConfig(model: ""))
        XCTAssertEqual(generator.errors["b.ckpt"], "Set a model first")
        XCTAssertNil(generator.generatingFile)
    }

    // MARK: - Missing previews

    private let loras = [
        DrawThingsLoRA(name: "sf_mara", filename: "sf_mara_lora_f16.ckpt", triggerWord: "sfmara"),
        DrawThingsLoRA(name: "am_jack", filename: "am_jack_lora_f16.ckpt"),
        DrawThingsLoRA(name: "sf_jun", filename: "sf_jun_lora_f16.ckpt", triggerWord: "sfjun"),
    ]

    func testMissingSkipsLoRAsWithPreviews() throws {
        let store = LoRAThumbnailStore(directory: dir)
        try store.save(makeImage(width: 10, height: 15), for: "am_jack_lora_f16.ckpt")
        let generator = LoRAPreviewGenerator(store: store, makeClient: { PreviewProvider() })
        XCTAssertEqual(generator.missing(in: loras).map(\.filename), ["sf_mara_lora_f16.ckpt", "sf_jun_lora_f16.ckpt"])
    }

    func testGenerateMissingRendersEachInTurnAndGoesOnAfterAFailure() async throws {
        let store = LoRAThumbnailStore(directory: dir)
        try store.save(makeImage(width: 10, height: 15), for: "am_jack_lora_f16.ckpt")
        let provider = PreviewProvider()
        provider.failFor = ["sf_mara_lora_f16.ckpt"]
        let generator = LoRAPreviewGenerator(store: store, makeClient: { provider })
        var base = baseConfig()
        base.loras = []

        generator.generateMissing(loras, style: "comic style", base: base)
        XCTAssertEqual(generator.batchRemaining, 2)
        await generator.waitForCompletion()

        XCTAssertEqual(provider.prompts, ["comic style, \(LoRAPreview.framing), sfmara",
                                          "comic style, \(LoRAPreview.framing), sfjun"])
        XCTAssertEqual(provider.configs.map { $0.loras.map(\.file) },
                       [["sf_mara_lora_f16.ckpt"], ["sf_jun_lora_f16.ckpt"]])
        XCTAssertEqual(provider.configs.map { $0.loras.first?.weight }, [1, 1])
        XCTAssertNotNil(generator.errors["sf_mara_lora_f16.ckpt"])
        XCTAssertFalse(store.hasThumbnail(for: "sf_mara_lora_f16.ckpt"))
        XCTAssertTrue(store.hasThumbnail(for: "sf_jun_lora_f16.ckpt"))
        XCTAssertEqual(generator.batchRemaining, 0)
        XCTAssertNil(generator.generatingFile)
    }

    func testGenerateMissingStopsWhenDrawThingsIsUnreachable() async {
        let provider = PreviewProvider()
        provider.connected = false
        let generator = LoRAPreviewGenerator(store: LoRAThumbnailStore(directory: dir), makeClient: { provider })
        generator.generateMissing(loras, style: "", base: baseConfig())
        await generator.waitForCompletion()
        XCTAssertTrue(provider.prompts.isEmpty)
        XCTAssertNotNil(generator.errors["sf_mara_lora_f16.ckpt"])
        XCTAssertEqual(generator.batchRemaining, 0)
    }

    func testGenerateMissingNeedsAModel() {
        let provider = PreviewProvider()
        let generator = LoRAPreviewGenerator(store: LoRAThumbnailStore(directory: dir), makeClient: { provider })
        generator.generateMissing(loras, style: "", base: baseConfig(model: ""))
        XCTAssertEqual(generator.errors["sf_jun_lora_f16.ckpt"], "Set a model first")
        XCTAssertEqual(generator.batchRemaining, 0)
        XCTAssertNil(generator.generatingFile)
    }

    func testCancelledRunDoesNotClearTheNextOne() async {
        let store = LoRAThumbnailStore(directory: dir)
        let provider = PreviewProvider()
        provider.gated = true
        let generator = LoRAPreviewGenerator(store: store, makeClient: { provider })

        generator.generateMissing(loras, style: "", base: baseConfig())
        generator.cancel()
        XCTAssertEqual(generator.batchRemaining, 0)
        generator.generate(loraFile: "am_jack_lora_f16.ckpt", weight: 1, triggerWord: nil, subject: nil,
                           style: "", base: baseConfig())
        // The new run waits in Draw Things while the cancelled run winds down; it must still show.
        for _ in 0..<200 where provider.waiting == 0 { await Task.yield() }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(provider.waiting, 1)
        XCTAssertEqual(generator.generatingFile, "am_jack_lora_f16.ckpt")
        provider.release()
        await generator.waitForCompletion()
        XCTAssertTrue(store.hasThumbnail(for: "am_jack_lora_f16.ckpt"))
        XCTAssertFalse(store.hasThumbnail(for: "sf_mara_lora_f16.ckpt"))
    }
}
