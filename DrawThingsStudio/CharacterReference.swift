//
//  CharacterReference.swift
//  DrawThingsStudio
//
//  Prompt and generation settings for a character's reference image
//

import Foundation

/// Builds the Draw Things request for a character reference image: the project's art style,
/// a multi-view character sheet framing and the character's description, in a landscape frame.
enum CharacterReference {
    static let framing = "character reference sheet, character turnaround, full body front view, side view and back view, "
        + "several facial expressions, same character in every view, neutral pose, plain white background"

    /// Art style, framing, then the character's prompt fragment, physical description, age,
    /// type and default clothing. Empty parts are left out.
    static func prompt(for character: StoryCharacter, project: StoryProject) -> String {
        [
            project.artStyle,
            framing,
            character.promptFragment,
            character.physicalDescription,
            character.age,
            character.species,
            character.clothingDefault
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: ", ")
    }

    /// The project's negative prompt plus the character's own.
    static func negativePrompt(for character: StoryCharacter, project: StoryProject) -> String {
        [project.baseNegativePrompt, character.negativePromptFragment]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// A 3:2 landscape frame, wide enough for several views side by side, with about the pixel
    /// area of the project's output, in multiples of 64.
    static func dimensions(for project: StoryProject) -> (width: Int, height: Int) {
        let area = Double(max(project.outputWidth, 64) * max(project.outputHeight, 64))
        let height = (area * 2 / 3).squareRoot()
        func snap(_ v: Double) -> Int { max(256, Int((v / 64).rounded()) * 64) }
        return (snap(height * 1.5), snap(height))
    }

    /// Project model, sampler, steps, guidance, shift and refiner; the character's LoRA and
    /// preferred seed; one image.
    static func config(for character: StoryCharacter, project: StoryProject) -> DrawThingsGenerationConfig {
        let size = dimensions(for: project)
        var loras: [DrawThingsGenerationConfig.LoRAConfig] = []
        if let file = character.loraFilename, !file.isEmpty {
            loras.append(.init(file: file, weight: character.loraWeight ?? 1.0))
        }
        var config = DrawThingsGenerationConfig(
            width: size.width,
            height: size.height,
            steps: project.baseSteps,
            guidanceScale: Double(project.baseGuidanceScale),
            seed: character.preferredSeed ?? -1,
            sampler: project.baseSampler,
            model: project.baseModelName,
            shift: Double(project.baseShift),
            strength: 1.0,
            negativePrompt: negativePrompt(for: character, project: project),
            loras: loras
        )
        if let refiner = project.baseRefinerModel, !refiner.isEmpty {
            config.refinerModel = refiner
            config.refinerStart = Double(project.baseRefinerStart ?? 0.7)
        }
        config.clipSkip = project.baseClipSkip
        config.batchCount = 1
        config.batchSize = 1
        return config
    }
}
