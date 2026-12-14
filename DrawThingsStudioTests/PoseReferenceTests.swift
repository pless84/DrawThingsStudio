import XCTest
import AppKit
import SwiftData
@testable import DrawThingsStudio

/// A scene's pose reference: sent as the starting canvas at the panel's size, with a default strength.
@MainActor
final class PoseReferenceTests: XCTestCase {

    private var container: ModelContainer!
    private var ctx: ModelContext!
    private var project: StoryProject!
    private var scene: StoryScene!

    override func setUpWithError() throws {
        container = try ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        ctx = ModelContext(container)
        project = StoryProject(name: "P", baseModelName: "m.ckpt")
        ctx.insert(project)
        scene = StoryScene(title: "S", sceneDescription: "two people", sortOrder: 0)
        ctx.insert(scene)
    }

    private func config() -> (AssembledPrompt, DrawThingsGenerationConfig) {
        let assembled = PromptAssembler.assemble(scene: scene, project: project, characters: [], settings: [])
        return (assembled, assembled.toGenerationConfig(project: project, scene: scene))
    }

    /// A `width`×`height` PNG: left half red, right half blue.
    private func png(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.red.setFill(); NSRect(x: 0, y: 0, width: width / 2, height: height).fill()
        NSColor.blue.setFill(); NSRect(x: width / 2, y: 0, width: width - width / 2, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    func testNoPoseIsTextToImage() {
        let (assembled, cfg) = config()
        XCTAssertNil(assembled.sourceImage)
        XCTAssertEqual(cfg.strength, 1.0)
    }

    func testPoseIsSourceImageWithDefaultStrength() {
        let data = png(width: 8, height: 8)
        scene.poseReferenceImageData = data
        let (assembled, cfg) = config()
        XCTAssertEqual(assembled.sourceImage, data)
        XCTAssertEqual(cfg.strength, PromptAssembler.poseReferenceStrength)
    }

    func testSceneStrengthWinsOverPoseDefault() {
        scene.poseReferenceImageData = png(width: 8, height: 8)
        scene.strengthOverride = 0.55
        XCTAssertEqual(config().1.strength, 0.55, accuracy: 0.0001)
    }

    func testPromptOverrideKeepsPose() {
        let data = png(width: 8, height: 8)
        scene.poseReferenceImageData = data
        scene.promptOverride = "custom"
        XCTAssertEqual(config().0.sourceImage, data)
    }

    func testCanvasFillsPanelSizeAndCropsCentre() throws {
        // A wide image on a square panel keeps its middle: red left of centre, blue right of it.
        let canvas = try XCTUnwrap(PoseReference.canvas(from: png(width: 400, height: 100), width: 64, height: 64))
        let cg = try XCTUnwrap(canvas.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(cg.width, 64)
        XCTAssertEqual(cg.height, 64)
        let rep = NSBitmapImageRep(cgImage: cg)
        let left = try XCTUnwrap(rep.colorAt(x: 4, y: 32)), right = try XCTUnwrap(rep.colorAt(x: 60, y: 32))
        XCTAssertGreaterThan(left.redComponent, 0.9)
        XCTAssertLessThan(left.blueComponent, 0.1)
        XCTAssertGreaterThan(right.blueComponent, 0.9)
        XCTAssertLessThan(right.redComponent, 0.1)
    }

    func testCanvasRejectsNonImageData() {
        XCTAssertNil(PoseReference.canvas(from: Data([1, 2, 3]), width: 64, height: 64))
    }

    func testBackupKeepsPose() throws {
        let data = png(width: 8, height: 8)
        scene.poseReferenceImageData = data
        let encoded = try JSONEncoder().encode(StorySceneBackup(from: scene))
        let restored = try JSONDecoder().decode(StorySceneBackup.self, from: encoded).toModel()
        XCTAssertEqual(restored.poseReferenceImageData, data)
    }

    func testOldBackupWithoutPoseStillDecodes() throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(StorySceneBackup(from: scene))) as? [String: Any])
        json.removeValue(forKey: "poseReferenceImageData")
        let decoded = try JSONDecoder().decode(StorySceneBackup.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.toModel().poseReferenceImageData)
    }
}
