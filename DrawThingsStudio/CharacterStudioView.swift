//
//  CharacterStudioView.swift
//  DrawThingsStudio
//
//  Character Studio: characters kept apart from any story. Stories add linked copies of
//  them (Story Studio → Characters → +), which can later be refreshed from here.
//

import SwiftUI
import SwiftData

struct CharacterStudioView: View {
    @ObservedObject var viewModel: StoryStudioViewModel
    @Environment(\.modelContext) private var modelContext
    @Query(filter: #Predicate<StoryCharacter> { $0.isInLibrary }) private var libraryCharacters: [StoryCharacter]
    @Query(filter: #Predicate<StoryCharacter> { !$0.isInLibrary }) private var storyCharacters: [StoryCharacter]
    @Query(sort: \StoryProject.modifiedAt, order: .reverse) private var projects: [StoryProject]

    @State private var selectedID: UUID?
    @State private var searchText = ""
    @State private var characterToDelete: StoryCharacter?
    @State private var addedMessage: String?
    /// The character list has keyboard focus (↑/↓ move between characters).
    @FocusState private var listFocused: Bool
    @AppStorage("dts.characterStudioStyleProjectID") private var styleProjectID = ""

    var body: some View {
        HStack(spacing: 0) {
            characterList
                .frame(width: 260)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .neuBackground()
        .focusedSceneValue(\.characterStudioActions, menuActions)
        .onAppear {
            viewModel.setModelContext(modelContext)
            if selectedID == nil { selectedID = sortedCharacters.first?.id }
            viewModel.characterStudioCharacterID = selectedID
        }
        .onChange(of: selectedID) { _, id in
            viewModel.characterStudioCharacterID = id
            addedMessage = nil
            backUp()
        }
        .onDisappear {
            viewModel.characterStudioCharacterID = nil
            backUp()
        }
        .alert(
            "Delete Character?",
            isPresented: Binding(get: { characterToDelete != nil }, set: { if !$0 { characterToDelete = nil } }),
            presenting: characterToDelete
        ) { character in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { delete(character) }
                .accessibilityIdentifier("characterStudio_confirmDelete")
        } message: { character in
            Text(Self.deleteMessage(name: character.name, storyCount: stories(using: character).count))
        }
    }

    // MARK: - List

    private var sortedCharacters: [StoryCharacter] {
        libraryCharacters.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var filteredCharacters: [StoryCharacter] {
        guard !searchText.isEmpty else { return sortedCharacters }
        return sortedCharacters.filter {
            $0.name.localizedCaseInsensitiveContains(searchText)
                || $0.promptFragment.localizedCaseInsensitiveContains(searchText)
        }
    }

    private var characterList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                NeuSectionHeader("Character Studio", icon: "person.crop.rectangle.stack")
                Spacer()
                Button(action: addCharacter) {
                    Image(systemName: "plus")
                }
                .buttonStyle(NeumorphicIconButtonStyle())
                .help(Shortcut.newItem.tooltip("New character"))
                .accessibilityLabel("New character")
                .accessibilityIdentifier("characterStudio_add")
            }
            .padding(12)

            HStack {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField("Search characters...", text: $searchText)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("characterStudio_search")
            }
            .padding(8)
            .background(Color.neuSurface)
            .cornerRadius(6)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            if libraryCharacters.isEmpty {
                Spacer()
                Text("No characters yet.\nAdd one with +.")
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(filteredCharacters) { character in
                            row(character)
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .focusable()
                .focused($listFocused)
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    guard press.modifiers.held.isEmpty else { return .ignored }
                    let ids = filteredCharacters.map(\.id)
                    if let id = CommandRouting.adjacentID(in: ids, from: selectedID, by: press.key == .upArrow ? -1 : 1) {
                        selectedID = id
                    }
                    return .handled
                }
            }
        }
    }

    private func row(_ character: StoryCharacter) -> some View {
        let storyCount = stories(using: character).count
        return HStack(spacing: 10) {
            CharacterThumbnail(character: character, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(character.name)
                    .font(.body)
                    .lineLimit(1)
                Text(storyCount == 0 ? "Not in a story" : "In \(storyCount) \(storyCount == 1 ? "story" : "stories")")
                    .font(.caption2)
                    .foregroundColor(.neuTextSecondary)
            }
            Spacer()
            if character.loraFilename?.isEmpty == false {
                Image(systemName: "link")
                    .font(.caption2)
                    .foregroundColor(.neuTextSecondary)
                    .help("Has a LoRA")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(selectedID == character.id ? Color.neuAccent.opacity(0.15) : Color.clear)
        .cornerRadius(6)
        .contentShape(Rectangle())
        .onTapGesture { selectedID = character.id; listFocused = true }
        .contextMenu {
            Button("Delete…", role: .destructive) { characterToDelete = character }
        }
        .accessibilityIdentifier("characterStudio_character_\(character.name)")
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if let character = libraryCharacters.first(where: { $0.id == selectedID }) {
            VStack(spacing: 0) {
                detailHeader(character)
                Divider()
                CharacterEditorView(character: character, viewModel: viewModel,
                                    styleProject: styleProject, isEmbedded: true)
                    .id(character.id)
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "person.crop.rectangle.stack")
                    .font(.system(size: 44))
                    .foregroundColor(.neuAccent)
                Text("Characters you make here can be added to any story.")
                    .foregroundColor(.neuTextSecondary)
                Button(action: addCharacter) {
                    Label("New Character", systemImage: "plus.circle")
                }
                .buttonStyle(NeumorphicButtonStyle(isProminent: true))
            }
        }
    }

    private func detailHeader(_ character: StoryCharacter) -> some View {
        let usedIn = stories(using: character)
        return HStack(spacing: 16) {
            Picker("Reference style", selection: styleSelection) {
                if projects.isEmpty { Text("No stories").tag("") }
                ForEach(projects) { project in
                    Text(project.name).tag(project.id.uuidString)
                }
            }
            .frame(maxWidth: 320)
            .help("The story whose art style and model Generate uses for the reference image")
            .accessibilityIdentifier("characterStudio_stylePicker")

            MissingLoRAPreviewsButton(styleProject: styleProject)

            Spacer()

            if let addedMessage {
                Text(addedMessage)
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)
            } else if !usedIn.isEmpty {
                Text("In " + usedIn.map(\.name).joined(separator: ", "))
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Menu {
                ForEach(projects) { project in
                    Button(project.name) { add(character, to: project) }
                        .disabled(usedIn.contains { $0.id == project.id })
                }
            } label: {
                Label("Add to Story", systemImage: "plus.rectangle.on.rectangle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(projects.isEmpty)
            .accessibilityIdentifier("characterStudio_addToStory")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: - Style story

    private var styleProject: StoryProject? {
        projects.first { $0.id.uuidString == styleProjectID } ?? projects.first
    }

    private var styleSelection: Binding<String> {
        Binding(get: { styleProject?.id.uuidString ?? "" }, set: { styleProjectID = $0 })
    }

    // MARK: - Actions

    /// What the Character menu and ⌘N do here.
    private var menuActions: CharacterStudioActions {
        let ids = filteredCharacters.map(\.id)
        let selected = libraryCharacters.first { $0.id == selectedID }
        let canGenerate = selected != nil && !viewModel.isGenerating && !viewModel.isGeneratingReference
            && (selected?.project != nil || styleProject != nil)
        return CharacterStudioActions(
            newCharacter: addCharacter,
            adjacentCharacter: { offset in
                guard let id = CommandRouting.adjacentID(in: ids, from: selectedID, by: offset) else { return nil }
                return { selectedID = id }
            },
            generateReference: canGenerate ? { [styleProject] in
                if let selected { viewModel.generateReferenceImage(for: selected, styleProject: styleProject) }
            } : nil
        )
    }

    /// Stories holding a linked copy of `character`.
    private func stories(using character: StoryCharacter) -> [StoryProject] {
        var seen = Set<UUID>()
        return storyCharacters
            .filter { $0.libraryCharacterId == character.id }
            .compactMap(\.project)
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Edits don't change the character count the app-wide backup watches, so back up here.
    private func backUp() {
        SwiftDataBackupManager.shared.backupCharacterLibrary(libraryCharacters)
    }

    private func addCharacter() {
        let character = CharacterLibrary.newLibraryCharacter(in: modelContext)
        searchText = ""
        selectedID = character.id
    }

    private func add(_ character: StoryCharacter, to project: StoryProject) {
        CharacterLibrary.addToProject(character, project: project, in: modelContext)
        addedMessage = "Added to \(project.name)"
    }

    private func delete(_ character: StoryCharacter) {
        if viewModel.referenceCharacterID == character.id { viewModel.cancelReferenceGeneration() }
        if selectedID == character.id { selectedID = nil }
        CharacterLibrary.delete(character, in: modelContext)
    }

    nonisolated static func deleteMessage(name: String, storyCount: Int) -> String {
        switch storyCount {
        case 0: return "\(name) will be removed from Character Studio."
        case 1: return "\(name) will be removed from Character Studio. The story that uses \(name) keeps its own copy."
        default: return "\(name) will be removed from Character Studio. The \(storyCount) stories that use \(name) keep their own copies."
        }
    }
}

/// A round avatar: the character's reference image cropped to a face (`CharacterAvatar`),
/// or the initial while there is no image or the crop is still being made.
struct CharacterThumbnail: View {
    let character: StoryCharacter
    var size: CGFloat = 24
    @State private var avatar: NSImage?

    var body: some View {
        let data = character.primaryReferenceImageData
        Group {
            if let data, let image = CharacterAvatar.cached(for: data) ?? avatar {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                initial
            }
        }
        .task(id: data.map(CharacterAvatar.cacheKey(for:))) {
            avatar = nil
            if let data { avatar = await CharacterAvatar.avatar(for: data) }
        }
    }

    private var initial: some View {
        Circle()
            .fill(Color.neuAccent.opacity(0.2))
            .frame(width: size, height: size)
            .overlay(
                Text(String(character.name.prefix(1)).uppercased())
                    .font(size > 30 ? .callout : .caption2)
                    .fontWeight(.bold)
                    .foregroundColor(.neuAccent)
            )
    }
}
