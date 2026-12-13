//
//  DrawThingsGRPCClient.swift
//  DrawThingsStudio
//
//  gRPC client implementation for Draw Things using DT-gRPC-Swift-Client
//

import Foundation
import AppKit
import OSLog
import DrawThingsClient

/// gRPC-based client for Draw Things image generation
@MainActor
final class DrawThingsGRPCClient: DrawThingsProvider {

    let transport: DrawThingsTransport = .grpc

    private let logger = Logger(subsystem: "com.drawthingsstudio", category: "drawthings-grpc")

    private let host: String
    private let port: Int
    private var client: DrawThingsClient?
    private var service: DrawThingsService?

    init(host: String = "127.0.0.1", port: Int = 7859) {
        self.host = host
        self.port = port
    }

    // MARK: - Connection

    func checkConnection() async -> Bool {
        do {
            let address = "\(host):\(port)"
            client = try DrawThingsClient(address: address, useTLS: true)
            await client?.connect()
            return client?.isConnected ?? false
        } catch {
            logger.error("Connection error: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Image Generation

    func generateImage(
        prompt: String,
        sourceImage: NSImage?,
        mask: NSImage?,
        config: DrawThingsGenerationConfig,
        onProgress: ((GenerationProgress) -> Void)?
    ) async throws -> [NSImage] {

        // Ensure we have a connected client
        if client == nil || client?.isConnected != true {
            let connected = await checkConnection()
            guard connected else {
                throw DrawThingsError.connectionFailed("Failed to connect to Draw Things via gRPC")
            }
        }

        // Convert our config to DrawThingsConfiguration
        let grpcConfig = convertConfig(config)
        RequestLogger.shared.logGRPCRequest(config: grpcConfig, prompt: prompt, negativePrompt: config.negativePrompt)

        onProgress?(.starting)

        let isImg2Img = sourceImage != nil
        logger.info("Starting \(isImg2Img ? "img2img" : "txt2img") generation")

        do {
            // The service-level call is what DrawThingsClient.generateImage wraps; it also
            // takes hints, which carry the moodboard.
            let service = try grpcService()
            let configData = try grpcConfig.toFlatBufferData()
            let imageData = try sourceImage.map { try ImageHelpers.imageToDTTensor($0, forceRGB: true) }
            let maskData = try mask.map { try ImageHelpers.imageToDTTensor($0, forceRGB: true) }
            let hints = try Self.moodboardHints(config.moodboard)
            if !hints.isEmpty {
                logger.info("Sending \(config.moodboard.count) moodboard reference(s)")
            }

            let results = try await service.generateImage(
                prompt: prompt,
                negativePrompt: config.negativePrompt,
                configuration: configData,
                image: imageData,
                mask: maskData,
                hints: hints
            )
            let images = try results.map { try ImageHelpers.dtTensorToImage($0) }

            onProgress?(.complete)

            for (idx, img) in images.enumerated() {
                logger.debug("Image \(idx): \(img.pixelWidth)x\(img.pixelHeight) pixels")
            }
            logger.info("Generated \(images.count) image(s) via \(isImg2Img ? "img2img" : "txt2img")")

            // PlatformImage is NSImage on macOS, so we can return directly
            return images

        } catch {
            onProgress?(.failed(error.localizedDescription))
            throw DrawThingsError.requestFailed(-1, error.localizedDescription)
        }
    }

    // MARK: - Fetch Models

    func fetchModels() async throws -> [DrawThingsModel] {
        cachedEchoReply = nil // Force fresh fetch
        let echoReply = try await fetchEchoReply()

        // Strategy 1: Check if files array contains model filenames
        let modelExtensions = [".ckpt", ".safetensors"]
        let filesModels = echoReply.files.filter { file in
            let lower = file.lowercased()
            return modelExtensions.contains(where: { lower.hasSuffix($0) }) &&
                   !lower.contains("lora") // Exclude LoRAs from model list
        }

        if !filesModels.isEmpty {
            logger.info("Found \(filesModels.count) models from files array")
            return filesModels.map { DrawThingsModel(filename: $0) }
        }

        // Strategy 2: Parse binary override data (offloaded to background — scanning large Data on main actor is slow)
        if echoReply.hasOverride && !echoReply.override.models.isEmpty {
            let data = echoReply.override.models
            let modelNames = await Task.detached(priority: .userInitiated) {
                self.extractStrings(from: data, withExtensions: modelExtensions)
            }.value
            if !modelNames.isEmpty {
                logger.info("Found \(modelNames.count) models from override data")
                return modelNames.map { DrawThingsModel(filename: $0) }
            }
        }

        logger.info("No models found in gRPC echo response")
        return []
    }

    // MARK: - Fetch LoRAs

    func fetchLoRAs() async throws -> [DrawThingsLoRA] {
        let echoReply = try await fetchEchoReply()

        // Strategy 1: Check if files array contains LoRA filenames
        let loraExtensions = [".safetensors", ".ckpt"]
        let filesLoRAs = echoReply.files.filter { file in
            let lower = file.lowercased()
            return lower.contains("lora") && loraExtensions.contains(where: { lower.hasSuffix($0) })
        }

        // Names and trigger words, when the override data is Draw Things' LoRA JSON.
        let metadata = echoReply.hasOverride ? DrawThingsLoRA.metadata(fromJSON: echoReply.override.loras) : nil
        if let metadata {
            let triggers = metadata.values.filter { $0.triggerWord != nil }.count
            logger.info("LoRA metadata: \(metadata.count) LoRAs, \(triggers) with trigger words")
        }

        if !filesLoRAs.isEmpty {
            logger.info("Found \(filesLoRAs.count) LoRAs from files array")
            let loras = filesLoRAs.map { DrawThingsLoRA(filename: $0) }
            return metadata.map { DrawThingsLoRA.merging(loras, metadata: $0) } ?? loras
        }

        if let metadata, !metadata.isEmpty {
            return DrawThingsLoRA.merging([], metadata: metadata)
        }

        // Strategy 2: Parse binary override data (offloaded to background — scanning large Data on main actor is slow)
        if echoReply.hasOverride && !echoReply.override.loras.isEmpty {
            let data = echoReply.override.loras
            let loraNames = await Task.detached(priority: .userInitiated) {
                self.extractStrings(from: data, withExtensions: loraExtensions)
            }.value
            if !loraNames.isEmpty {
                logger.info("Found \(loraNames.count) LoRAs from override data")
                return loraNames.map { DrawThingsLoRA(filename: $0) }
            }
        }

        logger.info("No LoRAs found in gRPC echo response")
        return []
    }

    // MARK: - Moodboard

    /// Longest side a reference image is sent at; Draw Things scales moodboard images down
    /// anyway, and a full-size Float16 tensor of a large sheet is tens of megabytes.
    static let moodboardMaxSide: CGFloat = 1024

    /// One "shuffle" hint holding every reference with its weight, as Draw Things' own moodboard does.
    /// Unreadable images are skipped.
    static func moodboardHints(_ references: [DrawThingsGenerationConfig.MoodboardReference]) throws -> [HintProto] {
        let tensors: [TensorAndWeight] = try references.compactMap { ref in
            guard let image = NSImage(data: ref.imageData) else { return nil }
            var entry = TensorAndWeight()
            entry.tensor = try ImageHelpers.imageToDTTensor(scaledForMoodboard(image), forceRGB: true)
            entry.weight = Float(ref.weight)
            return entry
        }
        guard !tensors.isEmpty else { return [] }
        var hint = HintProto()
        hint.hintType = "shuffle"
        hint.tensors = tensors
        return [hint]
    }

    /// `image` scaled so its longest side is at most `moodboardMaxSide` pixels (exact pixels,
    /// independent of the screen's backing scale).
    static func scaledForMoodboard(_ image: NSImage) -> NSImage {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let longest = CGFloat(max(cg.width, cg.height))
        guard longest > moodboardMaxSide else { return image }
        let scale = moodboardMaxSide / longest
        let width = max(1, Int((CGFloat(cg.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(cg.height) * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = ctx.makeImage() else { return image }
        return NSImage(cgImage: scaled, size: NSSize(width: width, height: height))
    }

    // MARK: - Echo

    private func grpcService() throws -> DrawThingsService {
        if let service { return service }
        let created = try DrawThingsService(address: "\(host):\(port)", useTLS: true)
        service = created
        return created
    }

    private var cachedEchoReply: EchoReply?

    private func fetchEchoReply() async throws -> EchoReply {
        if let cached = cachedEchoReply {
            return cached
        }

        let service = try grpcService()
        let reply = try await service.echo()
        cachedEchoReply = reply
        logger.debug("Echo response received: files=\(reply.files.count), hasOverride=\(reply.hasOverride)")

        return reply
    }

    // MARK: - FlatBuffer String Extraction

    /// Extract readable filenames from FlatBuffer binary data.
    /// FlatBuffer strings are stored as: [uint32 length][utf8 bytes][null terminator]
    /// We scan for strings that end with known file extensions.
    private nonisolated func extractStrings(from data: Data, withExtensions extensions: [String]) -> [String] {
        guard data.count > 4 else { return [] }

        var results: [String] = []
        let bytes = [UInt8](data)

        // Strategy 1: Scan for uint32 length-prefixed strings (FlatBuffer format)
        var i = 0
        while i < bytes.count - 4 {
            let len = Int(bytes[i]) | (Int(bytes[i+1]) << 8) | (Int(bytes[i+2]) << 16) | (Int(bytes[i+3]) << 24)

            // Reasonable string length (1-500 chars) and must fit in remaining data
            if len > 0 && len < 500 && i + 4 + len <= bytes.count {
                if let str = String(bytes: bytes[(i+4)..<(i+4+len)], encoding: .utf8) {
                    let lower = str.lowercased()
                    if extensions.contains(where: { lower.hasSuffix($0) }) && !results.contains(str) {
                        results.append(str)
                        // Skip past this string to avoid re-matching
                        i += 4 + len
                        continue
                    }
                }
            }
            i += 1
        }

        // Strategy 2: If no results, try scanning for null-terminated strings
        if results.isEmpty {
            var currentString = Data()
            for byte in bytes {
                if byte == 0 {
                    if let str = String(data: currentString, encoding: .utf8), !str.isEmpty {
                        let lower = str.lowercased()
                        if extensions.contains(where: { lower.hasSuffix($0) }) && !results.contains(str) {
                            results.append(str)
                        }
                    }
                    currentString = Data()
                } else if byte >= 32 && byte < 127 { // Printable ASCII
                    currentString.append(byte)
                } else {
                    currentString = Data() // Reset on non-printable
                }
            }
        }

        // Strategy 3: If still no results, try to find extension patterns in raw bytes
        if results.isEmpty {
            let dataString = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) ?? ""
            // Use regex to find potential filenames
            let pattern = "[a-zA-Z0-9_\\-./]+\\.(?:safetensors|ckpt)"
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
                let range = NSRange(dataString.startIndex..., in: dataString)
                let matches = regex.matches(in: dataString, range: range)
                for match in matches {
                    if let swiftRange = Range(match.range, in: dataString) {
                        let filename = String(dataString[swiftRange])
                        if !results.contains(filename) {
                            results.append(filename)
                        }
                    }
                }
            }
        }

        return results.sorted()
    }

    // MARK: - Config Conversion

    func convertConfig(_ config: DrawThingsGenerationConfig) -> DrawThingsConfiguration {
        // Map sampler string to SamplerType
        let sampler = mapSampler(config.sampler)

        // Convert LoRAs
        let loras = config.loras.map { lora in
            LoRAConfig(
                file: lora.file,
                weight: Float(lora.weight),
                mode: mapLoRAMode(lora.mode)
            )
        }

        // Detect model family for text encoder and shift defaults
        let modelFamily = LatentModelFamily.detect(from: config.model)
        let modelLower = config.model.lowercased()

        // T5 text encoder: needed for Flux, zImage, and SD3 families
        let useT5: Bool
        switch modelFamily {
        case .flux, .zImage, .sd3:
            useT5 = true
        default:
            useT5 = false
        }

        // Resolution-dependent shift: use config value if set, otherwise auto-detect
        // Flux uses resolution-dependent shift; zImage turbo models do NOT
        let useResolutionDependentShift: Bool
        if let explicit = config.resolutionDependentShift {
            useResolutionDependentShift = explicit
        } else {
            switch modelFamily {
            case .flux:
                useResolutionDependentShift = true
            default:
                useResolutionDependentShift = false
            }
        }

        // CFG Zero Star: use config value if set, otherwise auto-detect
        // Turbo/distilled models typically need cfgZeroStar for correct low-guidance output
        let useCfgZeroStar: Bool
        if let explicit = config.cfgZeroStar {
            useCfgZeroStar = explicit
        } else {
            useCfgZeroStar = modelLower.contains("turbo")
        }

        logger.debug("Model config: model=\(config.model), family=\(modelFamily.rawValue), sampler=\(config.sampler), gamma=\(config.stochasticSamplingGamma), t5=\(useT5), resDependentShift=\(useResolutionDependentShift), cfgZeroStar=\(useCfgZeroStar)")

        return DrawThingsConfiguration(
            width: Int32(config.width),
            height: Int32(config.height),
            steps: Int32(config.steps),
            model: config.model,
            sampler: sampler,
            guidanceScale: Float(config.guidanceScale),
            seed: config.seed >= 0 ? Int64(config.seed) : nil,
            clipSkip: Int32(config.sanitizedClipSkip ?? 1),
            loras: loras,
            shift: Float(config.shift),
            batchCount: Int32(config.batchCount),
            batchSize: Int32(config.batchSize),
            strength: Float(config.strength),
            cfgZeroStar: useCfgZeroStar,
            stochasticSamplingGamma: Float(config.stochasticSamplingGamma),
            resolutionDependentShift: useResolutionDependentShift,
            t5TextEncoder: useT5,
            refinerModel: config.refinerModel.isEmpty ? nil : config.refinerModel,
            refinerStart: Float(config.refinerStart),
            seedMode: mapSeedMode(config.seedMode)
        )
    }

    private func mapSampler(_ name: String) -> SamplerType {
        let lowercased = name.lowercased().replacingOccurrences(of: " ", with: "")

        switch lowercased {
        case "dpm++2mkarras", "dpmpp2mkarras":
            return .dpmpp2mkarras
        case "eulera", "euler_a":
            return .eulera
        case "ddim":
            return .ddim
        case "plms":
            return .plms
        case "dpm++sdekarras", "dpmppsdekarras":
            return .dpmppsdekarras
        case "unipc":
            return .unipc
        case "lcm":
            return .lcm
        case "eulerasubstep":
            return .eulerasubstep
        case "dpm++sdesubstep", "dpmppsdesubstep":
            return .dpmppsdesubstep
        case "tcd", "tcdtrailing":
            return .tcd
        case "euleratrailing", "euler_a_trailing":
            return .euleratrailing
        case "dpm++sdetrailing", "dpmppsdetrailing":
            return .dpmppsdetrailing
        case "dpm++2mays", "dpmpp2mays":
            return .dpmpp2mays
        case "euleraays":
            return .euleraays
        case "dpm++sdeays", "dpmppsdeays":
            return .dpmppsdeays
        case "dpm++2mtrailing", "dpmpp2mtrailing":
            return .dpmpp2mtrailing
        case "ddimtrailing":
            return .ddimtrailing
        case "unipctrailing":
            return .unipctrailing
        case "unipcays":
            return .unipcays
        default:
            // Default to DPM++ 2M Karras
            return .dpmpp2mkarras
        }
    }

    private func mapLoRAMode(_ mode: String) -> LoRAMode {
        switch mode.lowercased() {
        case "all":
            return .all
        case "base":
            return .base
        case "refiner":
            return .refiner
        default:
            return .all
        }
    }

    private func mapSeedMode(_ mode: String) -> Int32 {
        let normalized = mode.lowercased().replacingOccurrences(of: " ", with: "")
        switch normalized {
        case "legacy":
            return 0
        case "torchcpucompatible":
            return 1
        case "scalealike":
            return 2
        case "nvidiagpucompatible":
            return 3
        default:
            return 2 // Default to Scale Alike
        }
    }
}
