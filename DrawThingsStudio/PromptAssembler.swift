//
//  PromptAssembler.swift
//  DrawThingsStudio
//
//  Translates story characters, scenes, and settings into Draw Things prompts and configs
//

import Foundation

// MARK: - Assembled Prompt

/// The output of prompt assembly — everything needed to generate a scene
struct AssembledPrompt {
    let positivePrompt: String
    let negativePrompt: String
    let moodboardImages: [Data]
    let moodboardWeights: [Double]
    let loras: [(file: String, weight: Double)]
    let sourceImage: Data?

    /// Character, appearance and setting reference images paired with their weights.
    var moodboardReferences: [DrawThingsGenerationConfig.MoodboardReference] {
        zip(moodboardImages, moodboardWeights).map { .init(imageData: $0, weight: $1) }
    }

    /// Convert to a DrawThingsGenerationConfig with project defaults
    func toGenerationConfig(project: StoryProject, scene: StoryScene) -> DrawThingsGenerationConfig {
        // Panel-size-aware dimensions only when the scene has an explicit size hint and no
        // override; otherwise explicit overrides, with project output for the unset side.
        let width: Int
        let height: Int
        if scene.widthOverride == nil && scene.heightOverride == nil && scene.panelSizeHint != nil {
            let d = PanelSizing.dimensions(forHint: scene.panelSizeHint, project: project)
            width = d.width
            height = d.height
        } else {
            width = scene.widthOverride ?? project.outputWidth
            height = scene.heightOverride ?? project.outputHeight
        }
        var config = DrawThingsGenerationConfig(
            width: width,
            height: height,
            steps: scene.stepsOverride ?? project.baseSteps,
            guidanceScale: Double(scene.guidanceOverride ?? project.baseGuidanceScale),
            seed: scene.seedOverride ?? -1,
            sampler: project.baseSampler,
            model: project.baseModelName,
            shift: Double(project.baseShift),
            strength: Double(scene.strengthOverride ?? 1.0),
            negativePrompt: negativePrompt,
            loras: loras.map { DrawThingsGenerationConfig.LoRAConfig(file: $0.file, weight: $0.weight) }
        )

        // A pose reference is the starting canvas: unless the scene sets a strength, keep
        // enough of it for layout and poses; otherwise full txt2img
        if sourceImage != nil, scene.strengthOverride == nil {
            config.strength = PromptAssembler.poseReferenceStrength
        }

        // Apply refiner from project defaults
        if let rm = project.baseRefinerModel, !rm.isEmpty {
            config.refinerModel = rm
            config.refinerStart = Double(project.baseRefinerStart ?? 0.7)
        }
        config.clipSkip = project.baseClipSkip
        config.moodboard = moodboardReferences

        return config
    }
}

// MARK: - Prompt Assembler

/// Assembles scene prompts from story elements
struct PromptAssembler {

    /// Assemble a complete prompt for a scene
    /// - Parameters:
    ///   - scene: The scene to generate
    ///   - project: The parent project (for art style and defaults)
    ///   - characters: All project characters (used to resolve presences)
    ///   - settings: All project settings (used to resolve scene setting)
    /// - Returns: An AssembledPrompt ready for generation
    static func assemble(
        scene: StoryScene,
        project: StoryProject,
        characters: [StoryCharacter],
        settings: [StorySetting]
    ) -> AssembledPrompt {
        // Build once — used in both the override fast-path and the full assembly below
        let characterMap = Dictionary(uniqueKeysWithValues: characters.map { ($0.id, $0) })
        let moodboard = collectMoodboard(scene: scene, characterMap: characterMap, settings: settings)

        // If there's a full prompt override, use it directly
        if let override = scene.promptOverride, !override.isEmpty {
            return AssembledPrompt(
                positivePrompt: override,
                negativePrompt: scene.negativePromptOverride ?? project.baseNegativePrompt ?? "",
                moodboardImages: moodboard.map(\.image),
                moodboardWeights: moodboard.map(\.weight),
                loras: collectLoRAs(scene: scene, characterMap: characterMap),
                sourceImage: scene.poseReferenceImageData
            )
        }

        // Auto-assemble prompt from components
        var fragments: [String] = []

        // 1. Art style
        if let artStyle = project.artStyle, !artStyle.isEmpty {
            fragments.append(artStyle)
        }

        // 2. Character fragments, one per character with its expression bound to it.
        // The cast comes before the action: an action that mentions body parts ("two
        // large hands") before anyone is described makes the model draw extra people.
        for presence in scene.characterPresences {
            let charFragment = buildCharacterFragment(
                presence: presence,
                characterMap: characterMap
            )
            if !charFragment.isEmpty {
                fragments.append(charFragment)
            }
        }

        // 3. What happens, before the place
        if !scene.sceneDescription.isEmpty {
            fragments.append(scene.sceneDescription)
        }
        if let action = scene.actionDescription, !action.isEmpty {
            fragments.append(action)
        }

        // 4. Setting
        if let settingId = scene.settingId,
           let setting = settings.first(where: { $0.id == settingId }) {
            var settingParts: [String] = [setting.promptFragment]
            if let time = setting.timeOfDay, !time.isEmpty { settingParts.append(time) }
            if let weather = setting.weather, !weather.isEmpty { settingParts.append(weather) }
            if let lighting = setting.lighting, !lighting.isEmpty { settingParts.append(lighting) }
            fragments.append(settingParts.joined(separator: ", "))
        }

        // 5. Camera/composition/mood
        var cinematicParts: [String] = []
        if let camera = scene.cameraAngle, !camera.isEmpty { cinematicParts.append(camera) }
        if let comp = scene.composition, !comp.isEmpty { cinematicParts.append(comp) }
        if let mood = scene.mood, !mood.isEmpty { cinematicParts.append("\(mood) mood") }
        if !cinematicParts.isEmpty {
            fragments.append(cinematicParts.joined(separator: ", "))
        }

        // 6. Scene suffix
        if let suffix = scene.promptSuffix, !suffix.isEmpty {
            fragments.append(suffix)
        }

        // A lone character gets "solo" so the model doesn't add a second person.
        // It goes right after the art style, where early tokens weigh more.
        if needsSoloTag(scene: scene, characterMap: characterMap, fragments: fragments) {
            let hasArtStyle = !(project.artStyle ?? "").isEmpty
            fragments.insert(soloTag, at: hasArtStyle ? 1 : 0)
        }

        let positivePrompt = fragments
            .filter { !$0.isEmpty }
            .joined(separator: ", ")

        // Assemble negative prompt
        var negParts: [String] = []
        if let baseNeg = project.baseNegativePrompt, !baseNeg.isEmpty {
            negParts.append(baseNeg)
        }
        if let sceneNeg = scene.negativePromptOverride, !sceneNeg.isEmpty {
            negParts.append(sceneNeg)
        }
        // Add character negative fragments
        for presence in scene.characterPresences {
            if let char = characterMap[presence.characterId],
               let neg = char.negativePromptFragment, !neg.isEmpty {
                negParts.append(neg)
            }
        }
        // Add setting negative fragment
        if let settingId = scene.settingId,
           let setting = settings.first(where: { $0.id == settingId }),
           let neg = setting.negativePromptFragment, !neg.isEmpty {
            negParts.append(neg)
        }
        let negativePrompt = negParts.joined(separator: ", ")

        return AssembledPrompt(
            positivePrompt: positivePrompt,
            negativePrompt: negativePrompt,
            moodboardImages: moodboard.map(\.image),
            moodboardWeights: moodboard.map(\.weight),
            loras: collectLoRAs(scene: scene, characterMap: characterMap),
            sourceImage: scene.poseReferenceImageData
        )
    }

    // MARK: - Pose Reference

    /// Strength used with a pose reference when the scene sets none: how much of the image is redrawn.
    /// Measured with flat colour sketches on flux_2_klein at 4 steps: 0.9 and below returned the
    /// sketch almost unchanged, 0.98 lost the pose; 0.95 kept the pose and painted the figures.
    static let poseReferenceStrength = 0.95

    // MARK: - Solo Tag

    static let soloTag = "solo"

    /// True when exactly one of the scene's characters exists in the project and
    /// no fragment already says "solo" as a whole word.
    static func needsSoloTag(
        scene: StoryScene,
        characterMap: [UUID: StoryCharacter],
        fragments: [String]
    ) -> Bool {
        let resolved = scene.characterPresences.filter { characterMap[$0.characterId] != nil }
        guard resolved.count == 1 else { return false }
        return !fragments.contains { fragment in
            fragment.lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" })
                .contains(Substring(soloTag))
        }
    }

    // MARK: - Character Fragment Building

    /// Build a prompt fragment for a single character presence in a scene
    private static func buildCharacterFragment(
        presence: SceneCharacterPresence,
        characterMap: [UUID: StoryCharacter]
    ) -> String {
        guard let character = characterMap[presence.characterId] else { return "" }

        var parts: [String] = []

        // Base identity or appearance override
        if let appearanceId = presence.appearanceId,
           let appearance = character.appearances.first(where: { $0.id == appearanceId }) {
            // Use appearance-specific prompt if available
            if let promptOverride = appearance.promptOverride, !promptOverride.isEmpty {
                parts.append(promptOverride)
            } else {
                parts.append(character.promptFragment)
            }

            // Appearance-specific overrides
            if let clothing = appearance.clothingOverride {
                appendUnlessRepeated(clothing, to: &parts)
            }
            if let physical = appearance.physicalChanges {
                appendUnlessRepeated(physical, to: &parts)
            }

            // Expression: scene override > appearance override
            if let expr = presence.expressionOverride, !expr.isEmpty {
                parts.append(expressionPhrase(expr))
            } else if let expr = appearance.expressionOverride, !expr.isEmpty {
                parts.append(expressionPhrase(expr))
            }
        } else {
            // Default appearance
            parts.append(character.promptFragment)
            if let clothing = character.clothingDefault {
                appendUnlessRepeated(clothing, to: &parts)
            }
            if let expr = presence.expressionOverride, !expr.isEmpty {
                parts.append(expressionPhrase(expr))
            }
        }

        // Pose
        if let pose = presence.poseDescription, !pose.isEmpty {
            parts.append(pose)
        }

        // Position hint
        if let position = presence.positionHint, !position.isEmpty {
            parts.append("on the \(position)")
        }

        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// "surprised" → "with a surprised expression", so the model ties it to the character
    /// before it rather than reading it as the scene's mood. Phrases that already say
    /// "expression", or start with "with", are kept as written.
    static func expressionPhrase(_ expression: String) -> String {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("with ") { return trimmed }
        if lower.contains("expression") { return "with \(trimmed)" }
        let article = lower.first.map { "aeiou".contains($0) } == true ? "an" : "a"
        return "with \(article) \(lower) expression"
    }

    /// Appends the comma-separated items of `text` that the fragment doesn't already
    /// contain (imports often repeat the outfit in both the description and the clothing field).
    private static func appendUnlessRepeated(_ text: String, to parts: inout [String]) {
        let existing = parts.map(normalizeForComparison)
        let newItems = text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { item in
                let normalized = normalizeForComparison(item)
                return !normalized.isEmpty && !existing.contains { $0.contains(normalized) }
            }
        if !newItems.isEmpty { parts.append(newItems.joined(separator: ", ")) }
    }

    private static func normalizeForComparison(_ text: String) -> String {
        text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ")
    }

    // MARK: - Moodboard Collection

    /// Weight for a character reference when the character has none set.
    static let defaultCharacterMoodboardWeight = 0.5
    /// Weight for a setting reference.
    static let settingMoodboardWeight = 0.5

    /// Reference images for the moodboard, with their weights.
    ///
    /// A character with a LoRA sends no reference: the LoRA already carries the look, and
    /// a reference sheet (the same person drawn several times) on top of it makes the
    /// model duplicate the character or add limbs.
    static func collectMoodboard(
        scene: StoryScene,
        characterMap: [UUID: StoryCharacter],
        settings: [StorySetting]
    ) -> [(image: Data, weight: Double)] {
        var refs: [(image: Data, weight: Double)] = []

        for presence in scene.characterPresences {
            guard let character = characterMap[presence.characterId] else { continue }
            if effectiveLoRA(presence: presence, character: character) != nil { continue }

            let appearance = presence.appearanceId.flatMap { aid in
                character.appearances.first(where: { $0.id == aid })
            }
            // Appearance-specific reference takes priority
            if let refData = appearance?.referenceImageData ?? character.primaryReferenceImageData {
                refs.append((refData, character.moodboardWeight ?? defaultCharacterMoodboardWeight))
            }
        }

        if let settingId = scene.settingId,
           let setting = settings.first(where: { $0.id == settingId }),
           let refData = setting.referenceImageData {
            refs.append((refData, settingMoodboardWeight))
        }

        return refs
    }

    // MARK: - LoRA Collection

    /// The LoRA a presence uses (appearance override first), with its set weight if any.
    static func effectiveLoRA(
        presence: SceneCharacterPresence,
        character: StoryCharacter
    ) -> (file: String, weight: Double?)? {
        if let appearanceId = presence.appearanceId,
           let appearance = character.appearances.first(where: { $0.id == appearanceId }),
           let file = appearance.loraFilenameOverride, !file.isEmpty {
            return (file, appearance.loraWeightOverride)
        }
        if let file = character.loraFilename, !file.isEmpty {
            return (file, character.loraWeight)
        }
        return nil
    }

    /// Collect LoRAs from characters in the scene
    private static func collectLoRAs(
        scene: StoryScene,
        characterMap: [UUID: StoryCharacter]
    ) -> [(file: String, weight: Double)] {
        var loras: [(file: String, weight: Double)] = []
        var seenFiles = Set<String>()

        for presence in scene.characterPresences {
            guard let character = characterMap[presence.characterId],
                  let lora = effectiveLoRA(presence: presence, character: character),
                  seenFiles.insert(lora.file).inserted else { continue }
            loras.append((file: lora.file, weight: lora.weight ?? 1.0))
        }

        return loras
    }

    // MARK: - Preview

    /// Generate a human-readable preview of what the assembler will produce
    static func preview(
        scene: StoryScene,
        project: StoryProject,
        characters: [StoryCharacter],
        settings: [StorySetting]
    ) -> String {
        let assembled = assemble(scene: scene, project: project, characters: characters, settings: settings)
        var lines: [String] = []
        lines.append("Prompt: \(assembled.positivePrompt)")
        if !assembled.negativePrompt.isEmpty {
            lines.append("Negative: \(assembled.negativePrompt)")
        }
        if !assembled.moodboardImages.isEmpty {
            lines.append("Moodboard: \(assembled.moodboardImages.count) reference(s)")
        }
        if !assembled.loras.isEmpty {
            let loraDesc = assembled.loras.map { "\($0.file) @ \($0.weight)" }.joined(separator: ", ")
            lines.append("LoRAs: \(loraDesc)")
        }
        return lines.joined(separator: "\n")
    }
}
