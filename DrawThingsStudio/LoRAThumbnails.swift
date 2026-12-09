//
//  LoRAThumbnails.swift
//  DrawThingsStudio
//
//  Preview thumbnails for LoRAs. Draw Things keeps no preview images, so the app renders one
//  per LoRA (its trigger word on a plain background, in a chosen style) and stores it as
//  Application Support/DrawThingsStudio/LoRAThumbnails/<LoRA file>.png.
//

import AppKit
import Combine
import SwiftUI

// MARK: - Store

@MainActor
final class LoRAThumbnailStore: ObservableObject {
    static let shared = LoRAThumbnailStore()

    let directory: URL
    /// Bumped on every change so views showing thumbnails redraw.
    @Published private(set) var revision = 0
    private var cache: [String: NSImage] = [:]
    private var missing: Set<String> = []

    /// Longest side of a stored thumbnail, in pixels.
    static let maxPixelSize: CGFloat = 384

    /// `directory` is for tests.
    init(directory: URL? = nil) {
        self.directory = directory ?? {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            return appSupport.appendingPathComponent("DrawThingsStudio/LoRAThumbnails", isDirectory: true)
        }()
    }

    /// File for a LoRA's thumbnail; path separators in the name can't escape the folder.
    nonisolated static func fileName(for loraFile: String) -> String {
        let safe = loraFile.map { "/:\\".contains($0) ? "_" : $0 }
        return String(safe) + ".png"
    }

    func url(for loraFile: String) -> URL {
        directory.appendingPathComponent(Self.fileName(for: loraFile))
    }

    func image(for loraFile: String) -> NSImage? {
        guard !loraFile.isEmpty else { return nil }
        if let image = cache[loraFile] { return image }
        if missing.contains(loraFile) { return nil }
        guard let image = NSImage(contentsOf: url(for: loraFile)) else {
            missing.insert(loraFile)
            return nil
        }
        cache[loraFile] = image
        return image
    }

    func hasThumbnail(for loraFile: String) -> Bool { image(for: loraFile) != nil }

    /// Saves `image`, scaled down to `maxPixelSize`, as the LoRA's thumbnail.
    func save(_ image: NSImage, for loraFile: String) throws {
        guard let data = Self.thumbnailPNG(from: image) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url(for: loraFile), options: .atomic)
        cache[loraFile] = NSImage(data: data)
        missing.remove(loraFile)
        revision += 1
    }

    func remove(for loraFile: String) {
        try? FileManager.default.removeItem(at: url(for: loraFile))
        cache[loraFile] = nil
        missing.insert(loraFile)
        revision += 1
    }

    nonisolated static func thumbnailPNG(from image: NSImage) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1, maxPixelSize / CGFloat(max(cg.width, cg.height)))
        let width = max(1, Int((CGFloat(cg.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(cg.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: scaled).representation(using: .png, properties: [:])
    }
}

// MARK: - Request

/// Prompt and settings for a LoRA preview: the LoRA alone, upper body, plain background,
/// a fixed seed so previews of different LoRAs compare fairly.
enum LoRAPreview {
    static let framing = "solo, portrait, upper body, looking at viewer, plain light grey background"
    static let seed = 42

    /// Style, framing, the trigger word, then `subject` (e.g. the character's description), so
    /// the preview looks like the character. The trigger is left out when `subject` already
    /// contains it; the LoRA's display name is used when there is neither.
    static func prompt(style: String, triggerWord: String?, subject: String?, displayName: String) -> String {
        let trigger = triggerWord?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let subject = subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var who = [String]()
        if !trigger.isEmpty, subject.range(of: trigger, options: .caseInsensitive) == nil {
            who.append(trigger)
        }
        if !subject.isEmpty { who.append(subject) }
        if who.isEmpty { who.append(displayName) }
        return ([style.trimmingCharacters(in: .whitespacesAndNewlines), framing] + who)
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// `base` with only this LoRA, the preview seed, one image, in a 2:3 frame of about the
    /// base's pixel area capped at 1024×1536.
    static func config(loraFile: String, weight: Double, base: DrawThingsGenerationConfig) -> DrawThingsGenerationConfig {
        var config = base
        config.loras = [.init(file: loraFile, weight: weight)]
        config.seed = seed
        config.batchCount = 1
        config.batchSize = 1
        config.strength = 1.0
        let area = min(Double(max(base.width, 64) * max(base.height, 64)), 1024 * 1536)
        let width = (area * 2 / 3).squareRoot()
        func snap(_ v: Double) -> Int { max(256, Int((v / 64).rounded()) * 64) }
        config.width = snap(width)
        config.height = snap(width * 1.5)
        return config
    }

    /// Base settings from a story: its model, sampler, steps, guidance, shift, refiner,
    /// CLIP skip, negative prompt and output size.
    static func baseConfig(project: StoryProject) -> DrawThingsGenerationConfig {
        var config = DrawThingsGenerationConfig(
            width: project.outputWidth,
            height: project.outputHeight,
            steps: project.baseSteps,
            guidanceScale: Double(project.baseGuidanceScale),
            seed: seed,
            sampler: project.baseSampler,
            model: project.baseModelName,
            shift: Double(project.baseShift),
            strength: 1.0,
            negativePrompt: project.baseNegativePrompt ?? "",
            loras: []
        )
        if let refiner = project.baseRefinerModel, !refiner.isEmpty {
            config.refinerModel = refiner
            config.refinerStart = Double(project.baseRefinerStart ?? 0.7)
        }
        config.clipSkip = project.baseClipSkip
        return config
    }
}

// MARK: - Generator

/// Renders LoRA previews with Draw Things, one at a time.
@MainActor
final class LoRAPreviewGenerator: ObservableObject {
    static let shared = LoRAPreviewGenerator()

    @Published private(set) var generatingFile: String?
    @Published private(set) var progress: Double = 0
    /// Last failure per LoRA file.
    @Published private(set) var errors: [String: String] = [:]

    private let store: LoRAThumbnailStore
    private let makeClient: @MainActor () -> any DrawThingsProvider
    private var task: Task<Void, Never>?
    /// Bumped per run, so a cancelled run's cleanup can't clear a newer one.
    private var run = 0

    init(store: LoRAThumbnailStore? = nil,
         makeClient: (@MainActor () -> any DrawThingsProvider)? = nil) {
        self.store = store ?? .shared
        self.makeClient = makeClient ?? { AppSettings.shared.createDrawThingsClient() }
    }

    var isGenerating: Bool { generatingFile != nil }
    /// Previews left in a "Make missing previews" run, the one being rendered included; 0 when none runs.
    @Published private(set) var batchRemaining = 0

    func generate(loraFile: String, weight: Double, triggerWord: String?, subject: String?,
                  style: String, base: DrawThingsGenerationConfig) {
        guard !loraFile.isEmpty, generatingFile == nil else { return }
        guard !base.model.isEmpty else {
            errors[loraFile] = "Set a model first"
            return
        }
        errors[loraFile] = nil
        generatingFile = loraFile
        progress = 0
        run += 1
        let run = run
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let client = self.makeClient()
                guard await client.checkConnection() else {
                    throw DrawThingsError.connectionFailed("Draw Things is not reachable")
                }
                try await self.render(loraFile: loraFile, weight: weight, triggerWord: triggerWord,
                                      subject: subject, style: style, base: base, client: client)
            } catch is CancellationError {
            } catch {
                self.errors[loraFile] = error.localizedDescription
            }
            self.finish(run)
        }
    }

    /// The LoRAs in `loras` that have no preview yet.
    func missing(in loras: [DrawThingsLoRA]) -> [DrawThingsLoRA] {
        loras.filter { !$0.filename.isEmpty && !store.hasThumbnail(for: $0.filename) }
    }

    /// Renders a preview, one after another, for every LoRA in `loras` without one, at weight 1
    /// with its trigger word. A failed LoRA is noted in `errors` and the run goes on; it stops when
    /// Draw Things can't be reached or on `cancel()`.
    func generateMissing(_ loras: [DrawThingsLoRA], style: String, base: DrawThingsGenerationConfig) {
        guard generatingFile == nil else { return }
        let queue = missing(in: loras)
        guard !queue.isEmpty else { return }
        guard !base.model.isEmpty else {
            for lora in queue { errors[lora.filename] = "Set a model first" }
            return
        }
        batchRemaining = queue.count
        generatingFile = queue[0].filename
        progress = 0
        run += 1
        let run = run
        task = Task { [weak self] in
            guard let self else { return }
            let client = self.makeClient()
            guard await client.checkConnection() else {
                self.errors[queue[0].filename] = DrawThingsError
                    .connectionFailed("Draw Things is not reachable").localizedDescription
                self.finish(run)
                return
            }
            for (index, lora) in queue.enumerated() {
                if Task.isCancelled { break }
                self.batchRemaining = queue.count - index
                self.generatingFile = lora.filename
                self.progress = 0
                self.errors[lora.filename] = nil
                do {
                    try await self.render(loraFile: lora.filename, weight: 1, triggerWord: lora.triggerWord,
                                          subject: nil, style: style, base: base, client: client)
                } catch is CancellationError {
                    break
                } catch {
                    self.errors[lora.filename] = error.localizedDescription
                }
            }
            self.finish(run)
        }
    }

    private func render(loraFile: String, weight: Double, triggerWord: String?, subject: String?,
                        style: String, base: DrawThingsGenerationConfig,
                        client: any DrawThingsProvider) async throws {
        let prompt = LoRAPreview.prompt(style: style, triggerWord: triggerWord, subject: subject,
                                        displayName: DrawThingsLoRA(filename: loraFile).name)
        let config = LoRAPreview.config(loraFile: loraFile, weight: weight, base: base)
        let images = try await client.generateImage(prompt: prompt, config: config) { [weak self] p in
            Task { @MainActor in self?.progress = p.fraction }
        }
        try Task.checkCancellation()
        guard let image = images.first else { throw DrawThingsError.invalidResponse }
        try store.save(image, for: loraFile)
    }

    private func finish(_ run: Int) {
        guard run == self.run else { return }
        generatingFile = nil
        progress = 0
        batchRemaining = 0
        task = nil
    }

    func cancel() {
        task?.cancel()
        task = nil
        generatingFile = nil
        progress = 0
        batchRemaining = 0
    }

    /// Waits for the running preview (tests).
    func waitForCompletion() async { await task?.value }
}

// MARK: - Views

/// A LoRA's preview thumbnail, or a placeholder when it has none.
struct LoRAThumbnailView: View {
    let loraFile: String
    var size: CGFloat = 28
    @ObservedObject private var store = LoRAThumbnailStore.shared

    var body: some View {
        let _ = store.revision
        if let image = store.image(for: loraFile) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size / 6, style: .continuous))
                .help(loraFile)
        } else {
            RoundedRectangle(cornerRadius: size / 6, style: .continuous)
                .fill(Color.neuAccent.opacity(0.12))
                .frame(width: size, height: size)
                .overlay(
                    Image(systemName: "photo")
                        .font(.system(size: size * 0.4))
                        .foregroundColor(.neuAccent.opacity(0.6))
                )
                .help("No preview yet")
        }
    }
}

/// A larger preview of the chosen LoRA with a "Make preview" / "Remake" button.
/// Without `base` (no model to render with) only the thumbnail shows.
struct LoRAPreviewPanel: View {
    let loraFile: String
    var weight: Double = 1.0
    var subject: String?
    var style: String = ""
    var base: DrawThingsGenerationConfig?
    /// Why a preview can't be made right now, shown instead of the button.
    var unavailableReason: String?

    @ObservedObject private var generator = LoRAPreviewGenerator.shared
    @ObservedObject private var store = LoRAThumbnailStore.shared
    @ObservedObject private var assets = DrawThingsAssetManager.shared

    private var triggerWord: String? {
        assets.loras.first { $0.filename == loraFile }?.triggerWord
    }

    var body: some View {
        let _ = store.revision
        let hasPreview = store.hasThumbnail(for: loraFile)
        HStack(alignment: .top, spacing: 10) {
            LoRAThumbnailView(loraFile: loraFile, size: 72)
            VStack(alignment: .leading, spacing: 4) {
                if let triggerWord, !triggerWord.isEmpty {
                    Text("Trigger: \(triggerWord)")
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                        .textSelection(.enabled)
                }
                if generator.generatingFile == loraFile {
                    ProgressView(value: generator.progress)
                        .frame(width: 140)
                    Button("Cancel") { generator.cancel() }
                        .font(.caption)
                        .buttonStyle(NeumorphicPlainButtonStyle())
                } else if let base, unavailableReason == nil {
                    Button {
                        generator.generate(loraFile: loraFile, weight: weight, triggerWord: triggerWord,
                                           subject: subject, style: style, base: base)
                    } label: {
                        Label(hasPreview ? "Remake preview" : "Make preview", systemImage: "wand.and.stars")
                    }
                    .font(.caption)
                    .buttonStyle(NeumorphicPlainButtonStyle())
                    .disabled(generator.isGenerating)
                    .help(generator.isGenerating
                          ? "Wait for the other LoRA preview to finish"
                          : "Render this LoRA once with Draw Things and keep the image as its thumbnail")
                    .accessibilityIdentifier("loraPreview_make")
                } else if let unavailableReason {
                    Text(unavailableReason)
                        .font(.caption2)
                        .foregroundColor(.neuTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = generator.errors[loraFile], generator.generatingFile != loraFile {
                    Text(error)
                        .font(.caption2)
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// "Make missing previews": renders every Draw Things LoRA without a thumbnail in `styleProject`'s
/// art style and settings, with progress and Cancel while it runs.
struct MissingLoRAPreviewsButton: View {
    let styleProject: StoryProject?
    @ObservedObject private var generator = LoRAPreviewGenerator.shared
    @ObservedObject private var store = LoRAThumbnailStore.shared
    @ObservedObject private var assets = DrawThingsAssetManager.shared

    var body: some View {
        let missing = generator.missing(in: assets.loras)
        if generator.batchRemaining > 0 {
            HStack(spacing: 6) {
                ProgressView(value: generator.progress)
                    .frame(width: 60)
                Text("LoRA previews: \(generator.batchRemaining) left")
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)
                Button("Cancel") { generator.cancel() }
                    .font(.caption)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("loraPreview_batchCancel")
            }
        } else if !missing.isEmpty {
            Button {
                generator.generateMissing(missing, style: styleProject?.artStyle ?? "",
                                          base: styleProject.map(LoRAPreview.baseConfig(project:))
                                              ?? DrawThingsGenerationConfig(model: ""))
            } label: {
                Label("Make \(missing.count) LoRA preview\(missing.count == 1 ? "" : "s")",
                      systemImage: "wand.and.stars")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .disabled(styleProject == nil || generator.isGenerating)
            .help(styleProject == nil
                  ? "Create a story first: previews use a story's art style and model"
                  : "Renders a preview for every LoRA without one, in the reference style story")
            .accessibilityIdentifier("loraPreview_makeMissing")
        }
    }
}
