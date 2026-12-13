//
//  SettingReference.swift
//  DrawThingsStudio
//
//  Prompt and generation settings for a setting's (location's) reference image
//

import Foundation

/// Builds the Draw Things request for a setting reference image: the project's art style, an
/// empty establishing view of the location and the setting's description, in a landscape frame.
/// Scenes set there send the result as a moodboard image, so it shows the place without people.
enum SettingReference {
    static let framing = "establishing shot of an empty location, wide view showing the whole space, "
        + "no people, environment reference"

    /// Kept out of every setting reference, before the project's and the setting's own negatives.
    static let negativeFraming = "people, person, figures, characters, crowd, text"

    /// Art style, framing, then the setting's prompt fragment, time of day, weather and lighting.
    /// Empty parts are left out.
    static func prompt(for setting: StorySetting, project: StoryProject) -> String {
        [
            project.artStyle,
            framing,
            setting.promptFragment,
            setting.timeOfDay,
            setting.weather,
            setting.lighting
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: ", ")
    }

    /// The reference's own negatives, the project's negative prompt and the setting's own.
    static func negativePrompt(for setting: StorySetting, project: StoryProject) -> String {
        [negativeFraming, project.baseNegativePrompt, setting.negativePromptFragment]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// Project model, sampler, steps, guidance, shift, refiner and CLIP Skip in the same 3:2
    /// landscape frame as character sheets; no LoRAs (character LoRAs would add people); one image.
    static func config(for setting: StorySetting, project: StoryProject) -> DrawThingsGenerationConfig {
        let size = CharacterReference.dimensions(for: project)
        var config = DrawThingsGenerationConfig(
            width: size.width,
            height: size.height,
            steps: project.baseSteps,
            guidanceScale: Double(project.baseGuidanceScale),
            seed: -1,
            sampler: project.baseSampler,
            model: project.baseModelName,
            shift: Double(project.baseShift),
            strength: 1.0,
            negativePrompt: negativePrompt(for: setting, project: project)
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
