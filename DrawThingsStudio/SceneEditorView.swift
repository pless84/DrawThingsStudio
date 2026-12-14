//
//  SceneEditorView.swift
//  DrawThingsStudio
//
//  Scene composition editor with setting, characters, action, dialogue, camera, and prompt preview
//

import SwiftUI
import SwiftData

struct SceneEditorView: View {
    @Bindable var scene: StoryScene
    let project: StoryProject
    @ObservedObject var viewModel: StoryStudioViewModel

    var body: some View {
        VStack(spacing: 0) {
            // Scene header
            sceneHeader

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // Basic info
                    basicInfoSection

                    Divider()

                    // Setting
                    settingSection

                    Divider()

                    // Characters in scene
                    characterPresenceSection

                    Divider()

                    // Action & dialogue
                    narrativeSection

                    Divider()

                    // Camera & composition
                    cinematicSection

                    Divider()

                    // Pose reference
                    poseReferenceSection

                    Divider()

                    // Prompt controls
                    promptControlSection

                    Divider()

                    // Config overrides
                    configOverrideSection
                }
                .padding(20)
            }
        }
        .neuBackground()
        .onChange(of: scene.sceneDescription) { _, _ in viewModel.updateAssembledPrompt() }
        .onChange(of: scene.actionDescription) { _, _ in viewModel.updateAssembledPrompt() }
        .onChange(of: scene.settingId) { _, _ in viewModel.updateAssembledPrompt() }
        .onChange(of: scene.cameraAngle) { _, _ in viewModel.updateAssembledPrompt() }
        .onChange(of: scene.mood) { _, _ in viewModel.updateAssembledPrompt() }
        .onChange(of: scene.composition) { _, _ in viewModel.updateAssembledPrompt() }
        .onChange(of: scene.dialogueLinesJSON) { _, _ in viewModel.scheduleSceneContentChanged(scene) }
        .onChange(of: scene.narratorText) { _, _ in viewModel.scheduleSceneContentChanged(scene) }
    }

    // MARK: - Scene Header

    private var sceneHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: scene.isApproved ? "checkmark.circle.fill" : "film")
                .foregroundColor(scene.isApproved ? .green : .neuAccent)
                .font(.title3)

            VStack(alignment: .leading, spacing: 2) {
                TextField("Scene title", text: $scene.title)
                    .font(.title3)
                    .fontWeight(.semibold)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("sceneEditor_title")

                if let chapter = scene.chapter {
                    Text(chapter.title)
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                }
            }

            Spacer()

            // Scene navigation
            if let chapter = scene.chapter {
                let scenes = chapter.sortedScenes
                let currentIndex = scenes.firstIndex(where: { $0.id == scene.id })

                Button(action: { viewModel.selectAdjacentScene(by: -1) }) {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(NeumorphicIconButtonStyle())
                .disabled(viewModel.adjacentScene(by: -1) == nil)
                .help(Shortcut.previousPanel.tooltip("Previous panel"))
                .accessibilityLabel("Previous panel")

                Text("\((currentIndex ?? 0) + 1)/\(scenes.count)")
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)

                Button(action: { viewModel.selectAdjacentScene(by: 1) }) {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(NeumorphicIconButtonStyle())
                .disabled(viewModel.adjacentScene(by: 1) == nil)
                .help(Shortcut.nextPanel.tooltip("Next panel"))
                .accessibilityLabel("Next panel")
            }
        }
        .padding(16)
    }

    // MARK: - Basic Info

    private var basicInfoSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NeuSectionHeader("Scene Description", icon: "text.alignleft")

            TextEditor(text: $scene.sceneDescription)
                .font(.body)
                .frame(minHeight: 60, maxHeight: 100)
                .padding(6)
                .neuInset(cornerRadius: 8)
                .accessibilityIdentifier("sceneEditor_description")

            Text("What happens in this scene — used to build the prompt")
                .font(.caption)
                .foregroundColor(.neuTextSecondary)
        }
    }

    // MARK: - Setting Section

    private var settingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            NeuSectionHeader("Setting", icon: "map")

            Picker("Setting", selection: Binding(
                get: { scene.settingId },
                set: { scene.settingId = $0 }
            )) {
                Text("None").tag(UUID?.none)
                ForEach(project.settings.sorted(by: { $0.sortOrder < $1.sortOrder })) { setting in
                    Text(setting.name).tag(UUID?.some(setting.id))
                }
            }
            .accessibilityIdentifier("sceneEditor_setting")

            if let settingId = scene.settingId,
               let setting = project.settings.first(where: { $0.id == settingId }) {
                Text(setting.promptFragment)
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .neuInset(cornerRadius: 6)
            }
        }
    }

    // MARK: - Character Presence Section

    private var characterPresenceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                NeuSectionHeader("Characters", icon: "person.2")
                Spacer()

                // Add character menu
                Menu {
                    ForEach(project.characters.sorted(by: { $0.sortOrder < $1.sortOrder })) { character in
                        let isPresent = scene.characterPresences.contains { $0.characterId == character.id }
                        Button(action: {
                            if !isPresent {
                                viewModel.addCharacterToScene(character)
                            }
                        }) {
                            Label(character.name, systemImage: isPresent ? "checkmark" : "person.badge.plus")
                        }
                        .disabled(isPresent)
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.caption)
                }
                .menuStyle(.borderlessButton)
                .help("Add a character to this panel")
                .accessibilityLabel("Add character")
                .frame(width: 24)
                .accessibilityIdentifier("sceneEditor_addCharacter")
            }

            if scene.characterPresences.isEmpty {
                HStack {
                    Spacer()
                    Text("No characters in this scene")
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                        .padding(.vertical, 12)
                    Spacer()
                }
            } else {
                ForEach(scene.characterPresences) { presence in
                    characterPresenceRow(presence)
                }
            }
        }
    }

    private func characterPresenceRow(_ presence: SceneCharacterPresence) -> some View {
        let character = project.characters.first(where: { $0.id == presence.characterId })

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                // Character avatar
                if let character {
                    CharacterThumbnail(character: character, size: 28)
                } else {
                    Circle()
                        .fill(Color.neuAccent.opacity(0.2))
                        .frame(width: 28, height: 28)
                        .overlay(
                            Text(String((character?.name ?? "?").prefix(1)).uppercased())
                                .font(.caption2)
                                .fontWeight(.bold)
                                .foregroundColor(.neuAccent)
                        )
                }

                Text(character?.name ?? "Unknown")
                    .font(.subheadline)
                    .fontWeight(.medium)

                Spacer()

                Button(action: { viewModel.removeCharacterFromScene(presence) }) {
                    Image(systemName: "minus.circle")
                        .font(.caption)
                        .foregroundColor(.red.opacity(0.7))
                }
                .buttonStyle(NeumorphicIconButtonStyle())
                .help("Remove from this panel")
                .accessibilityLabel("Remove \(character?.name ?? "character") from panel")
            }

            // Presence details
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Expression")
                        .font(.caption2)
                        .foregroundColor(.neuTextSecondary)
                    TextField("happy, angry...", text: Binding(
                        get: { presence.expressionOverride ?? "" },
                        set: {
                            presence.expressionOverride = $0.isEmpty ? nil : $0
                            viewModel.updateAssembledPrompt()
                        }
                    ))
                    .font(.caption)
                    .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Pose")
                        .font(.caption2)
                        .foregroundColor(.neuTextSecondary)
                    TextField("standing, running...", text: Binding(
                        get: { presence.poseDescription ?? "" },
                        set: {
                            presence.poseDescription = $0.isEmpty ? nil : $0
                            viewModel.updateAssembledPrompt()
                        }
                    ))
                    .font(.caption)
                    .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Position")
                        .font(.caption2)
                        .foregroundColor(.neuTextSecondary)
                    Picker("", selection: Binding(
                        get: { presence.positionHint ?? "" },
                        set: {
                            presence.positionHint = $0.isEmpty ? nil : $0
                            viewModel.updateAssembledPrompt()
                        }
                    )) {
                        Text("—").tag("")
                        Text("Left").tag("left")
                        Text("Center").tag("center")
                        Text("Right").tag("right")
                    }
                    .font(.caption)
                }
            }

            // Appearance picker (if character has appearances)
            if let character = character, !character.appearances.isEmpty {
                HStack(spacing: 8) {
                    Text("Appearance:")
                        .font(.caption2)
                        .foregroundColor(.neuTextSecondary)

                    Picker("", selection: Binding(
                        get: { presence.appearanceId },
                        set: {
                            presence.appearanceId = $0
                            viewModel.updateAssembledPrompt()
                        }
                    )) {
                        Text("Default").tag(UUID?.none)
                        ForEach(character.sortedAppearances) { appearance in
                            Text(appearance.name).tag(UUID?.some(appearance.id))
                        }
                    }
                    .font(.caption)
                }
            }
        }
        .padding(10)
        .neuInset(cornerRadius: 8)
    }

    // MARK: - Narrative Section

    private var narrativeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NeuSectionHeader("Narrative", icon: "text.bubble")

            VStack(alignment: .leading, spacing: 4) {
                Text("Action")
                    .font(.subheadline)
                    .foregroundColor(.neuTextSecondary)
                TextField("What characters are doing", text: Binding(
                    get: { scene.actionDescription ?? "" },
                    set: { scene.actionDescription = $0.isEmpty ? nil : $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("sceneEditor_action")
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Narrator Text")
                    .font(.subheadline)
                    .foregroundColor(.neuTextSecondary)
                TextField("Caption or narration", text: Binding(
                    get: { scene.narratorText ?? "" },
                    set: { scene.narratorText = $0.isEmpty ? nil : $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("sceneEditor_narration")
            }

            DialogueLinesEditor(scene: scene, characters: project.characters.sorted { $0.sortOrder < $1.sortOrder })
        }
    }

    // MARK: - Cinematic Section

    private var cinematicSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NeuSectionHeader("Camera & Composition", icon: "camera")

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Camera Angle")
                        .font(.subheadline)
                        .foregroundColor(.neuTextSecondary)
                    Picker("", selection: Binding(
                        get: { scene.cameraAngle ?? "" },
                        set: { scene.cameraAngle = $0.isEmpty ? nil : $0 }
                    )) {
                        Text("—").tag("")
                        Text("Close-up").tag("close-up shot")
                        Text("Medium shot").tag("medium shot")
                        Text("Wide shot").tag("wide shot")
                        Text("Extreme close-up").tag("extreme close-up")
                        Text("Bird's eye").tag("bird's eye view")
                        Text("Low angle").tag("low angle shot")
                        Text("High angle").tag("high angle shot")
                        Text("Dutch angle").tag("dutch angle")
                        Text("Over the shoulder").tag("over the shoulder shot")
                    }
                    .accessibilityIdentifier("sceneEditor_camera")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Composition")
                        .font(.subheadline)
                        .foregroundColor(.neuTextSecondary)
                    TextField("rule of thirds, centered...", text: Binding(
                        get: { scene.composition ?? "" },
                        set: { scene.composition = $0.isEmpty ? nil : $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Mood")
                        .font(.subheadline)
                        .foregroundColor(.neuTextSecondary)
                    Picker("", selection: Binding(
                        get: { scene.mood ?? "" },
                        set: { scene.mood = $0.isEmpty ? nil : $0 }
                    )) {
                        Text("—").tag("")
                        Text("Tense").tag("tense")
                        Text("Peaceful").tag("peaceful")
                        Text("Dramatic").tag("dramatic")
                        Text("Mysterious").tag("mysterious")
                        Text("Romantic").tag("romantic")
                        Text("Action").tag("action-packed")
                        Text("Melancholy").tag("melancholic")
                        Text("Joyful").tag("joyful")
                        Text("Eerie").tag("eerie")
                    }
                    .accessibilityIdentifier("sceneEditor_mood")
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Panel Size Hint (for export)")
                    .font(.subheadline)
                    .foregroundColor(.neuTextSecondary)
                Picker("", selection: Binding(
                    get: { scene.panelSizeHint ?? "full" },
                    set: { scene.panelSizeHint = $0 }
                )) {
                    Text("Full page").tag("full")
                    Text("Half page").tag("half")
                    Text("Quarter page").tag("quarter")
                    Text("Wide strip").tag("wide")
                }
            }
        }
    }

    // MARK: - Pose Reference Section

    private var poseReferenceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            NeuSectionHeader("Pose Reference", icon: "figure.2")

            if let data = scene.poseReferenceImageData, let image = NSImage(data: data) {
                HStack(alignment: .top, spacing: 12) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 160, maxHeight: 120)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel("Pose reference image")

                    VStack(alignment: .leading, spacing: 8) {
                        Button("Replace") { viewModel.importPoseReference(for: scene) }
                            .buttonStyle(NeumorphicPlainButtonStyle())
                            .accessibilityIdentifier("sceneEditor_replacePose")
                        Button("Remove") { scene.poseReferenceImageData = nil }
                            .buttonStyle(NeumorphicPlainButtonStyle())
                            .accessibilityIdentifier("sceneEditor_removePose")
                    }
                }
            } else {
                Button(action: { viewModel.importPoseReference(for: scene) }) {
                    Label("Import Pose Image", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(NeumorphicPlainButtonStyle())
                .accessibilityIdentifier("sceneEditor_importPose")
            }

            Text("The panel starts from this image, keeping its layout and poses: a photo, a 3D render or a rough sketch. Strength under Generation Overrides sets how much is redrawn (default \(String(format: "%.2f", PromptAssembler.poseReferenceStrength)); lower keeps more of the image, but few-step models keep it almost unchanged below about 0.9)")
                .font(.caption)
                .foregroundColor(.neuTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Prompt Control Section

    private var promptControlSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NeuSectionHeader("Prompt Control", icon: "text.quote")

            VStack(alignment: .leading, spacing: 4) {
                Text("Prompt Override (bypasses auto-assembly)")
                    .font(.subheadline)
                    .foregroundColor(.neuTextSecondary)
                TextField("Leave empty to use auto-assembled prompt", text: Binding(
                    get: { scene.promptOverride ?? "" },
                    set: {
                        scene.promptOverride = $0.isEmpty ? nil : $0
                        viewModel.updateAssembledPrompt()
                    }
                ))
                .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Prompt Suffix (appended to auto-assembled)")
                    .font(.subheadline)
                    .foregroundColor(.neuTextSecondary)
                TextField("Additional prompt text", text: Binding(
                    get: { scene.promptSuffix ?? "" },
                    set: {
                        scene.promptSuffix = $0.isEmpty ? nil : $0
                        viewModel.updateAssembledPrompt()
                    }
                ))
                .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Negative Prompt Override")
                    .font(.subheadline)
                    .foregroundColor(.neuTextSecondary)
                TextField("Override project negative prompt", text: Binding(
                    get: { scene.negativePromptOverride ?? "" },
                    set: { scene.negativePromptOverride = $0.isEmpty ? nil : $0 }
                ))
                .textFieldStyle(.roundedBorder)
            }
        }
    }

    // MARK: - Config Override Section

    private var configOverrideSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            NeuSectionHeader("Generation Overrides", icon: "slider.horizontal.3")
            Text("Leave empty to inherit from project defaults")
                .font(.caption)
                .foregroundColor(.neuTextSecondary)

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Width")
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                    TextField("\(project.outputWidth)", text: Binding(
                        get: {
                            if let w = scene.widthOverride { return String(w) }
                            return ""
                        },
                        set: { scene.widthOverride = Int($0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Height")
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                    TextField("\(project.outputHeight)", text: Binding(
                        get: {
                            if let h = scene.heightOverride { return String(h) }
                            return ""
                        },
                        set: { scene.heightOverride = Int($0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Steps")
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                    TextField("\(project.baseSteps)", text: Binding(
                        get: {
                            if let s = scene.stepsOverride { return String(s) }
                            return ""
                        },
                        set: { scene.stepsOverride = Int($0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 60)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Guidance")
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                    TextField(String(format: "%.1f", project.baseGuidanceScale), text: Binding(
                        get: {
                            if let g = scene.guidanceOverride { return String(format: "%.1f", g) }
                            return ""
                        },
                        set: { scene.guidanceOverride = Float($0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 60)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Seed")
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                    TextField("-1", text: Binding(
                        get: {
                            if let s = scene.seedOverride { return String(s) }
                            return ""
                        },
                        set: { scene.seedOverride = Int($0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Strength")
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                    TextField(scene.poseReferenceImageData == nil ? "1.0" : String(format: "%.2f", PromptAssembler.poseReferenceStrength), text: Binding(
                        get: {
                            if let s = scene.strengthOverride { return String(format: "%.2f", s) }
                            return ""
                        },
                        set: { scene.strengthOverride = Float($0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 60)
                }
            }
        }
    }
}

// MARK: - Structured Dialogue Editor

/// View identities for the dialogue rows (lines are stored without ids). Kept in step with adds and
/// removals, so removing one row does not hand the other rows (and a focused field) new identities.
struct DialogueRowIDs: Equatable {
    private(set) var ids: [UUID] = []

    /// Matches `count` after an outside change: missing ids are appended, extra ones dropped from the end.
    mutating func sync(count: Int) {
        if ids.count > count { ids.removeLast(ids.count - count) }
        while ids.count < count { ids.append(UUID()) }
    }

    /// Call before removing line `index` from the scene.
    mutating func remove(at index: Int) {
        if ids.indices.contains(index) { ids.remove(at: index) }
    }

    /// Fresh ids, e.g. when the editor switches to another scene.
    mutating func reset(count: Int) {
        ids = (0..<count).map { _ in UUID() }
    }

    /// The row's id; before the first sync the index stands in.
    func id(at index: Int) -> AnyHashable {
        ids.indices.contains(index) ? AnyHashable(ids[index]) : AnyHashable(index)
    }
}

/// Edits `scene.dialogueLines`: one row per line with speaker, text and balloon kind.
/// Legacy free-text dialogue (no JSON) is shown read-only with a "Convert" action.
struct DialogueLinesEditor: View {
    @Bindable var scene: StoryScene
    let characters: [StoryCharacter]
    @State private var rowIDs = DialogueRowIDs()

    private struct Row: Identifiable {
        let id: AnyHashable
        let index: Int
    }

    private var rows: [Row] {
        scene.dialogueLines.indices.map { Row(id: rowIDs.id(at: $0), index: $0) }
    }

    private static let otherTag = "other"
    private static let kinds: [BalloonKind] = [.speech, .thought, .shout]

    private var legacyText: String? {
        guard scene.dialogueLinesJSON == nil, let text = scene.dialogueText,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Dialogue")
                    .font(.subheadline)
                    .foregroundColor(.neuTextSecondary)
                Spacer()
                Button {
                    var lines = scene.dialogueLines
                    let first = characters.first
                    lines.append(DialogueLine(speakerCharacterId: first?.id, speakerName: first?.name ?? "",
                                              text: "", kind: .speech))
                    scene.dialogueLines = lines
                } label: {
                    Label("Add Line", systemImage: "plus")
                        .font(.caption)
                }
                .buttonStyle(NeumorphicPlainButtonStyle())
                .disabled(legacyText != nil)
                .accessibilityIdentifier("sceneEditor_addDialogueLine")
            }

            if let legacy = legacyText {
                Text(legacy)
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .neuInset(cornerRadius: 8)
                HStack {
                    Text("Legacy free-text dialogue. Convert to edit speakers and balloon kinds.")
                        .font(.caption2)
                        .foregroundColor(.neuTextSecondary)
                    Spacer()
                    Button("Convert") {
                        scene.dialogueLines = DialogueLine.parseLegacy(legacy, characters: characters)
                    }
                    .buttonStyle(NeumorphicButtonStyle())
                    .accessibilityIdentifier("sceneEditor_convertDialogue")
                }
            } else if scene.dialogueLines.isEmpty {
                Text("No dialogue. Add lines to letter speech balloons in Comic mode.")
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)
            } else {
                ForEach(rows) { row in
                    self.row(row.index)
                }
            }
        }
        .onAppear { rowIDs.sync(count: scene.dialogueLines.count) }
        .onChange(of: scene.dialogueLinesJSON) { _, _ in rowIDs.sync(count: scene.dialogueLines.count) }
        .onChange(of: scene.id) { _, _ in rowIDs.reset(count: scene.dialogueLines.count) }
    }

    private func row(_ index: Int) -> some View {
        HStack(spacing: 6) {
            Picker("Speaker", selection: speakerBinding(index)) {
                ForEach(characters) { c in
                    Text(c.name).tag(c.id.uuidString)
                }
                Divider()
                Text("Narrator/Other").tag(Self.otherTag)
            }
            .labelsHidden()
            .frame(width: 120)

            if line(index)?.speakerCharacterId == nil {
                TextField("Name", text: field(index, \.speakerName))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
            }

            TextField("Line", text: field(index, \.text))
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("sceneEditor_dialogueText_\(index)")

            Picker("Kind", selection: field(index, \.kind)) {
                ForEach(Self.kinds, id: \.self) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            .labelsHidden()
            .frame(width: 86)

            Button {
                var lines = scene.dialogueLines
                guard lines.indices.contains(index) else { return }
                rowIDs.remove(at: index)
                lines.remove(at: index)
                scene.dialogueLines = lines
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(NeumorphicIconButtonStyle())
            .help("Remove line")
            .accessibilityLabel("Remove line")
        }
    }

    private func line(_ index: Int) -> DialogueLine? {
        let lines = scene.dialogueLines
        return lines.indices.contains(index) ? lines[index] : nil
    }

    private func update(_ index: Int, _ change: (inout DialogueLine) -> Void) {
        var lines = scene.dialogueLines
        guard lines.indices.contains(index) else { return }
        change(&lines[index])
        scene.dialogueLines = lines
    }

    private func field<T>(_ index: Int, _ keyPath: WritableKeyPath<DialogueLine, T>) -> Binding<T> where T: Equatable {
        Binding(
            get: { line(index)?[keyPath: keyPath] ?? DialogueLine(speakerCharacterId: nil, speakerName: "", text: "", kind: .speech)[keyPath: keyPath] },
            set: { value in update(index) { $0[keyPath: keyPath] = value } }
        )
    }

    private func speakerBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: { line(index)?.speakerCharacterId?.uuidString ?? Self.otherTag },
            set: { tag in
                update(index) { l in
                    if let c = characters.first(where: { $0.id.uuidString == tag }) {
                        l.speakerCharacterId = c.id
                        l.speakerName = c.name
                    } else {
                        l.speakerCharacterId = nil
                        if characters.contains(where: { $0.name == l.speakerName }) { l.speakerName = "" }
                    }
                }
            }
        )
    }
}
