//
//  SearchableDropdown.swift
//  DrawThingsStudio
//
//  Reusable searchable dropdown component for model/sampler/LoRA selection
//

import SwiftUI

/// A searchable dropdown component that allows filtering and selecting from a list
struct SearchableDropdown<Item: Identifiable & Hashable>: View {
    let title: String
    let items: [Item]
    let itemLabel: (Item) -> String
    @Binding var selection: String
    var placeholder: String = "Search..."
    /// Optional view before each row's label (e.g. a LoRA thumbnail).
    var itemLeading: ((Item) -> AnyView)? = nil

    @State private var searchText = ""
    @State private var isExpanded = false
    @State private var isHovered = false
    @FocusState private var isSearchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var filteredItems: [Item] {
        if searchText.isEmpty {
            return items
        }
        return items.filter { item in
            itemLabel(item).localizedCaseInsensitiveContains(searchText)
        }
    }

    private var selectedItemLabel: String {
        if selection.isEmpty {
            return "Select \(title)"
        }
        if let item = items.first(where: { itemLabel($0) == selection || String(describing: $0.id) == selection }) {
            return itemLabel(item)
        }
        return selection
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Header with selection button
            Button {
                neuWithAnimation(.spring(response: 0.2, dampingFraction: 0.7)) {
                    isExpanded.toggle()
                    if isExpanded {
                        searchText = ""
                    }
                }
            } label: {
                HStack {
                    Text(selectedItemLabel)
                        .foregroundColor(selection.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer()

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .foregroundColor(.secondary)
                        .font(.caption)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isHovered ? Color.neuSurface.opacity(0.9) : Color.neuSurface)
                        .shadow(
                            color: isHovered ? Color.neuShadowDark.opacity(colorScheme == .dark ? 0.18 : 0.1) : Color.clear,
                            radius: 2, x: 1, y: 1
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(isHovered ? Color.neuShadowDark.opacity(0.15) : Color.clear, lineWidth: 0.5)
                )
            }
            .buttonStyle(.plain)
            .scaleEffect(isHovered ? 1.01 : 1.0)
            .neuAnimation(.spring(response: 0.2, dampingFraction: 0.7), value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
            .accessibilityLabel("\(title): \(selectedItemLabel)")
            .accessibilityHint("Double-tap to \(isExpanded ? "close" : "open") dropdown")

            // Dropdown panel
            if isExpanded {
                VStack(spacing: 0) {
                    // Search field
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                            .font(.caption)

                        TextField(placeholder, text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .focused($isSearchFocused)
                            .accessibilityLabel("Search \(title)")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.neuBackground)

                    Divider()

                    // Results list
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if filteredItems.isEmpty {
                                Text("No results")
                                    .foregroundColor(.secondary)
                                    .font(.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                            } else {
                                ForEach(filteredItems) { item in
                                    let label = itemLabel(item)
                                    let isSelected = selection == label || selection == String(describing: item.id)

                                    Button {
                                        selection = label
                                        neuWithAnimation(.easeInOut(duration: 0.2)) {
                                            isExpanded = false
                                        }
                                    } label: {
                                        HStack {
                                            if let itemLeading {
                                                itemLeading(item)
                                            }
                                            Text(label)
                                                .font(.caption)
                                                .lineLimit(1)
                                                .truncationMode(.middle)

                                            Spacer()

                                            if isSelected {
                                                Image(systemName: "checkmark")
                                                    .font(.caption)
                                                    .foregroundColor(.accentColor)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(isSelected ? Color.accentColor.opacity(0.1) : Color.clear)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(label)
                                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 200)
                }
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                .onAppear {
                    // Focus set while the field is still appearing is ignored, so typing
                    // would go to the previously focused field. Set it on the next turn.
                    DispatchQueue.main.async { isSearchFocused = true }
                }
            }
        }
    }
}

/// Simplified searchable dropdown for string items
struct SimpleSearchableDropdown: View {
    let title: String
    let items: [String]
    @Binding var selection: String
    var placeholder: String = "Search..."

    private struct StringItem: Identifiable, Hashable {
        let id: String
        var value: String { id }
    }

    var body: some View {
        SearchableDropdown(
            title: title,
            items: items.map { StringItem(id: $0) },
            itemLabel: { $0.value },
            selection: $selection,
            placeholder: placeholder
        )
    }
}

// MARK: - LoRA Configuration View

/// A row for configuring a single LoRA with weight slider
struct LoRAConfigRow: View {
    let lora: DrawThingsLoRA
    @Binding var weight: Double
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            // LoRA name
            Text(lora.name)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Weight slider
            HStack(spacing: 4) {
                Slider(value: $weight, in: 0...2, step: 0.1)
                    .frame(width: 80)
                    .accessibilityLabel("Weight for \(lora.name)")
                    .accessibilityValue(String(format: "%.1f", weight))

                Text(String(format: "%.1f", weight))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(.secondary)
                    .frame(width: 30, alignment: .trailing)
            }

            // Remove button
            Button {
                onRemove()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(.secondary)
                    .font(.caption)
            }
            .buttonStyle(NeumorphicIconButtonStyle())
            .accessibilityLabel("Remove \(lora.name)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.neuSurface)
        .cornerRadius(6)
    }
}

/// View for managing multiple LoRA configurations
struct LoRAConfigurationView: View {
    let availableLoRAs: [DrawThingsLoRA]
    @Binding var selectedLoRAs: [DrawThingsGenerationConfig.LoRAConfig]
    /// Settings a LoRA preview is rendered with (model, sampler, ...); nil = no "Make preview".
    var previewBase: DrawThingsGenerationConfig? = nil
    @ObservedObject private var previewGenerator = LoRAPreviewGenerator.shared

    @State private var showAddLoRA = false
    @State private var searchText = ""
    @State private var manualLoRAName = ""

    private var filteredLoRAs: [DrawThingsLoRA] {
        let alreadySelected = Set(selectedLoRAs.map { $0.file })
        let available = availableLoRAs.filter { !alreadySelected.contains($0.filename) }

        if searchText.isEmpty {
            return available
        }
        return available.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    /// Get display name for a LoRA config - use available list or fall back to filename
    private func displayName(for config: DrawThingsGenerationConfig.LoRAConfig) -> String {
        if let lora = availableLoRAs.first(where: { $0.filename == config.file }) {
            return lora.name
        }
        // Fall back to filename with cleanup
        return config.file
            .replacingOccurrences(of: ".safetensors", with: "")
            .replacingOccurrences(of: ".ckpt", with: "")
            .replacingOccurrences(of: "_", with: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Header
            HStack {
                Text("LoRAs")
                    .font(.caption.weight(.medium))

                Spacer()

                Button {
                    showAddLoRA.toggle()
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.callout)
                }
                .buttonStyle(NeumorphicIconButtonStyle())
                .accessibilityIdentifier("lora_addButton")
                .accessibilityLabel("Add LoRA")
            }

            // Selected LoRAs - always show, even if not in available list
            if selectedLoRAs.isEmpty {
                Text("No LoRAs selected")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(Array(selectedLoRAs.enumerated()), id: \.offset) { index, config in
                    LoRAConfigRowSimple(
                        name: displayName(for: config),
                        file: config.file,
                        weight: Binding(
                            get: { selectedLoRAs[index].weight },
                            set: { selectedLoRAs[index].weight = $0 }
                        ),
                        mode: Binding(
                            get: { selectedLoRAs[index].mode },
                            set: { selectedLoRAs[index].mode = $0 }
                        ),
                        onRemove: {
                            selectedLoRAs.remove(at: index)
                        }
                    )
                    .contextMenu {
                        if let previewBase {
                            Button(LoRAThumbnailStore.shared.hasThumbnail(for: config.file)
                                   ? "Remake Preview" : "Make Preview") {
                                previewGenerator.generate(
                                    loraFile: config.file, weight: config.weight,
                                    triggerWord: availableLoRAs.first { $0.filename == config.file }?.triggerWord,
                                    subject: nil, style: "", base: previewBase)
                            }
                            .disabled(previewGenerator.isGenerating)
                        }
                    }
                }
                if let file = previewGenerator.generatingFile,
                   selectedLoRAs.contains(where: { $0.file == file }) {
                    HStack(spacing: 6) {
                        Text("Preview of \(displayName(for: .init(file: file)))")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        ProgressView(value: previewGenerator.progress)
                        Button("Cancel") { previewGenerator.cancel() }
                            .font(.caption2)
                            .buttonStyle(.plain)
                    }
                }
                ForEach(selectedLoRAs.map(\.file).filter { previewGenerator.errors[$0] != nil }, id: \.self) { file in
                    Text("Preview failed: \(previewGenerator.errors[file] ?? "")")
                        .font(.caption2)
                        .foregroundColor(.red)
                }
            }

            // Add LoRA dropdown
            if showAddLoRA {
                VStack(spacing: 0) {
                    // Manual entry field (always available)
                    HStack {
                        Image(systemName: "pencil")
                            .foregroundColor(.secondary)
                            .font(.caption)

                        TextField("Enter LoRA filename...", text: $manualLoRAName)
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .onSubmit {
                                addManualLoRA()
                            }
                            .accessibilityIdentifier("lora_manualEntryField")
                            .accessibilityLabel("Enter LoRA filename manually")

                        if !manualLoRAName.isEmpty {
                            Button {
                                addManualLoRA()
                            } label: {
                                Image(systemName: "plus.circle.fill")
                                    .foregroundColor(.neuAccent)
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.neuSurface)

                    if !availableLoRAs.isEmpty {
                        Divider()

                        // Search field for available LoRAs
                        HStack {
                            Image(systemName: "magnifyingglass")
                                .foregroundColor(.secondary)
                                .font(.caption)

                            TextField("Search available LoRAs...", text: $searchText)
                                .textFieldStyle(.plain)
                                .font(.caption)
                                .accessibilityLabel("Search LoRAs")
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.neuBackground)

                        Divider()

                        // Results
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                if filteredLoRAs.isEmpty {
                                    Text("No matching LoRAs")
                                        .foregroundColor(.secondary)
                                        .font(.caption)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                } else {
                                    ForEach(filteredLoRAs) { lora in
                                        Button {
                                            selectedLoRAs.append(
                                                DrawThingsGenerationConfig.LoRAConfig(
                                                    file: lora.filename,
                                                    weight: 0.6
                                                )
                                            )
                                            showAddLoRA = false
                                            searchText = ""
                                        } label: {
                                            HStack(spacing: 8) {
                                                LoRAThumbnailView(loraFile: lora.filename, size: 28)
                                                Text(lora.name)
                                                    .font(.caption)
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 4)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Add \(lora.name)")
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 150)
                    }
                }
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
            }
        }
    }

    private func addManualLoRA() {
        let filename = manualLoRAName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !filename.isEmpty else { return }

        // Add extension if not present
        var finalFilename = filename
        if !finalFilename.lowercased().hasSuffix(".safetensors") && !finalFilename.lowercased().hasSuffix(".ckpt") {
            finalFilename += ".safetensors"
        }

        // Check if already selected
        guard !selectedLoRAs.contains(where: { $0.file == finalFilename }) else {
            manualLoRAName = ""
            return
        }

        selectedLoRAs.append(
            DrawThingsGenerationConfig.LoRAConfig(
                file: finalFilename,
                weight: 0.6
            )
        )
        manualLoRAName = ""
        showAddLoRA = false
    }
}

/// Simplified LoRA row that doesn't require a DrawThingsLoRA object
private struct LoRAConfigRowSimple: View {
    let name: String
    let file: String
    @Binding var weight: Double
    @Binding var mode: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            LoRAThumbnailView(loraFile: file, size: 32)

            // LoRA name
            Text(name)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Weight slider
            Slider(value: $weight, in: 0...2, step: 0.1)
                .frame(width: 70)
                .accessibilityLabel("Weight for \(name)")
                .accessibilityValue(String(format: "%.1f", weight))

            Text(String(format: "%.1f", weight))
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.secondary)
                .frame(width: 30, alignment: .trailing)

            // Mode picker
            Picker("", selection: $mode) {
                Text("All").tag("all")
                Text("Base").tag("base")
                Text("Refiner").tag("refiner")
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(width: 72)
            .accessibilityLabel("Mode for \(name)")

            // Remove button
            Button {
                onRemove()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(.secondary)
                    .font(.caption)
            }
            .buttonStyle(NeumorphicIconButtonStyle())
            .accessibilityLabel("Remove \(name)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.neuSurface)
        .cornerRadius(6)
    }
}

// MARK: - Model Selector View

/// A model selector that supports both dropdown selection and manual entry
struct ModelSelectorView: View {
    let availableModels: [DrawThingsModel]
    @Binding var selection: String
    var isLoading: Bool = false
    var label: String = "Model"
    /// Draw Things' local models. When given, entries not in this list are
    /// marked as cloud catalog entries and the selection is checked against it.
    var localModels: [DrawThingsModel]? = nil
    var onRefresh: (() -> Void)?

    @State private var isExpanded = false
    @State private var isManualEntry = false
    @State private var searchText = ""
    @State private var isHovered = false
    @FocusState private var isSearchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var filteredModels: [DrawThingsModel] {
        if searchText.isEmpty {
            return availableModels
        }
        return availableModels.filter { model in
            model.name.localizedCaseInsensitiveContains(searchText)
        }
    }

    private var localFilenames: Set<String>? {
        localModels.map { Set($0.map(\.filename)) }
    }

    /// True for cloud catalog entries that are not one of Draw Things' local files.
    private func isCloudOnly(_ model: DrawThingsModel, local: Set<String>?) -> Bool {
        guard let local else { return false }
        return !local.contains(model.filename)
    }

    private var displayText: String {
        if selection.isEmpty {
            return "Select Model"
        }
        if let model = availableModels.first(where: { $0.filename == selection }) {
            return model.name
        }
        return selection
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Header
            HStack {
                Text(label).font(.caption).foregroundColor(.neuTextSecondary)
                if isLoading {
                    ProgressView()
                        .scaleEffect(0.5)
                }
                Spacer()

                // Toggle for manual entry
                Button {
                    isManualEntry.toggle()
                    if isManualEntry {
                        isExpanded = false
                    }
                } label: {
                    Image(systemName: isManualEntry ? "list.bullet" : "pencil")
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                }
                .buttonStyle(NeumorphicIconButtonStyle())
                .accessibilityIdentifier("model_toggleManualEntry")
                .help(isManualEntry ? "Switch to dropdown" : "Enter model name manually")
                .accessibilityLabel(isManualEntry ? "Switch to dropdown selection" : "Switch to manual entry")

                // Refresh button
                if let onRefresh = onRefresh {
                    Button {
                        onRefresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                            .foregroundColor(.neuTextSecondary)
                    }
                    .buttonStyle(NeumorphicIconButtonStyle())
                    .accessibilityIdentifier("model_refreshButton")
                    .help("Refresh models from Draw Things")
                    .accessibilityLabel("Refresh models from Draw Things")
                }
            }

            // Input area
            if isManualEntry || availableModels.isEmpty {
                // Manual entry text field
                TextField("e.g., z_image_turbo_1.0_q8p.ckpt", text: $selection)
                    .textFieldStyle(NeumorphicTextFieldStyle())
                    .accessibilityIdentifier("model_manualEntryField")
                    .accessibilityLabel("Model filename")
            } else {
                // Dropdown selector
                VStack(spacing: 0) {
                    // Selection button
                    Button {
                        neuWithAnimation(.spring(response: 0.2, dampingFraction: 0.7)) {
                            isExpanded.toggle()
                            if isExpanded {
                                searchText = ""
                            }
                        }
                    } label: {
                        HStack {
                            Text(displayText)
                                .foregroundColor(selection.isEmpty ? .secondary : .primary)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Spacer()

                            if case .notInstalled = selectionCheck {
                                cloudBadge
                            }

                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .foregroundColor(.secondary)
                                .font(.caption)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isHovered ? Color.neuSurface.opacity(0.9) : Color.neuSurface)
                                .shadow(
                                    color: isHovered ? Color.neuShadowDark.opacity(colorScheme == .dark ? 0.18 : 0.1) : Color.clear,
                                    radius: 2, x: 1, y: 1
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(isHovered ? Color.neuShadowDark.opacity(0.15) : Color.clear, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .scaleEffect(isHovered ? 1.01 : 1.0)
                    .neuAnimation(.spring(response: 0.2, dampingFraction: 0.7), value: isHovered)
                    .onHover { hovering in
                        isHovered = hovering
                    }
                    .accessibilityLabel("Model: \(displayText)")
                    .accessibilityHint("Double-tap to \(isExpanded ? "close" : "open") dropdown")

                    // Dropdown panel
                    if isExpanded {
                        VStack(spacing: 0) {
                            // Search field
                            HStack {
                                Image(systemName: "magnifyingglass")
                                    .foregroundColor(.secondary)
                                    .font(.caption)

                                TextField("Search models...", text: $searchText)
                                    .textFieldStyle(.plain)
                                    .font(.caption)
                                    .focused($isSearchFocused)
                                    .accessibilityLabel("Search models")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Color.neuBackground)

                            Divider()

                            // Results list
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    if filteredModels.isEmpty {
                                        Text("No models found")
                                            .foregroundColor(.secondary)
                                            .font(.caption)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 8)
                                    } else {
                                        let local = LocalModelCheck.knownLocalFilenames(localModels)
                                        let installed = filteredModels.filter { !isCloudOnly($0, local: local) }
                                        let cloud = filteredModels.filter { isCloudOnly($0, local: local) }
                                        if local != nil && !installed.isEmpty {
                                            sectionHeader("Installed in Draw Things")
                                        }
                                        ForEach(installed) { model in
                                            modelRow(model, isCloud: false)
                                        }
                                        if !cloud.isEmpty {
                                            sectionHeader("Cloud catalog – not installed locally")
                                        }
                                        ForEach(cloud) { model in
                                            modelRow(model, isCloud: true)
                                        }
                                    }
                                }
                            }
                            .frame(maxHeight: 200)
                        }
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                        .onAppear {
                            isSearchFocused = true
                        }
                    }
                }
            }

            // Hint when no models available
            if availableModels.isEmpty && !isManualEntry {
                Text("Enter model filename manually or refresh to fetch from Draw Things")
                    .font(.caption2)
                    .foregroundColor(.neuTextSecondary)
            }

            // Whether the selection is one of Draw Things' local files
            switch selectionCheck {
            case .notInstalled:
                Label("Not installed in Draw Things. Pick a local model.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundColor(.orange)
                    .accessibilityIdentifier("model_notInstalledWarning")
            case .unverified:
                Label("Can't check this model: no local model list loaded. Refresh, or turn on “Enable Model Browsing” in Draw Things.", systemImage: "questionmark.circle")
                    .font(.caption2)
                    .foregroundColor(.neuTextSecondary)
                    .accessibilityIdentifier("model_unverifiedHint")
            case .empty, .local, nil:
                EmptyView()
            }
        }
    }

    /// Check of the selection against the local models; nil when no local list was given.
    private var selectionCheck: LocalModelCheck? {
        guard let local = localFilenames else { return nil }
        return LocalModelCheck.evaluate(model: selection, localFilenames: local)
    }

    private var cloudBadge: some View {
        Label("Cloud", systemImage: "cloud")
            .font(.caption2)
            .foregroundColor(.neuTextSecondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.neuBackground))
            .help("Cloud catalog entry, not a model file installed in Draw Things")
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundColor(.neuTextSecondary)
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private func modelRow(_ model: DrawThingsModel, isCloud: Bool) -> some View {
        let isSelected = selection == model.filename
        return Button {
            selection = model.filename
            neuWithAnimation(.easeInOut(duration: 0.2)) {
                isExpanded = false
            }
        } label: {
            HStack {
                Text(model.name)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundColor(isCloud ? .neuTextSecondary : .primary)

                Spacer()

                if isCloud {
                    cloudBadge
                }

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption)
                        .foregroundColor(.accentColor)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isSelected ? Color.accentColor.opacity(0.1) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isCloud ? "\(model.name), cloud catalog, not installed" : model.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Preview

#Preview {
    VStack(spacing: 20) {
        SimpleSearchableDropdown(
            title: "Sampler",
            items: DrawThingsSampler.builtIn.map { $0.name },
            selection: .constant("UniPC Trailing")
        )
        .frame(width: 250)

        LoRAConfigurationView(
            availableLoRAs: [
                DrawThingsLoRA(filename: "detail_tweaker.safetensors"),
                DrawThingsLoRA(filename: "add_more_details.safetensors"),
                DrawThingsLoRA(filename: "epi_noiseoffset.safetensors"),
            ],
            selectedLoRAs: .constant([
                DrawThingsGenerationConfig.LoRAConfig(file: "detail_tweaker.safetensors", weight: 0.6)
            ])
        )
        .frame(width: 300)
    }
    .padding()
    .background(Color.neuBackground)
}
