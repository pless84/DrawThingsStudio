//
//  CharacterLoRAPicker.swift
//  DrawThingsStudio
//
//  LoRA picker for characters and appearances: a searchable list of the LoRAs
//  Draw Things has, falling back to a text field when that list isn't loaded.
//

import SwiftUI

struct CharacterLoRAPicker: View {
    /// The LoRA filename; nil means no LoRA.
    @Binding var selection: String?
    var placeholder: String = "character_lora.safetensors"
    var accessibilityIdentifier: String = "characterEditor_lora"

    @ObservedObject private var assetManager = DrawThingsAssetManager.shared

    private var text: Binding<String> {
        Binding(
            get: { selection ?? "" },
            set: { selection = $0.isEmpty ? nil : $0 }
        )
    }

    /// True when a LoRA is set that Draw Things doesn't list (typo, or not imported).
    private var isUnknown: Bool {
        guard let selection, !selection.isEmpty, !assetManager.loras.isEmpty else { return false }
        return !assetManager.loras.contains { $0.filename == selection }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                if assetManager.loras.isEmpty {
                    TextField(placeholder, text: text)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier(accessibilityIdentifier)
                } else {
                    SearchableDropdown(
                        title: "LoRA",
                        items: assetManager.loras,
                        itemLabel: { $0.filename },
                        selection: text,
                        placeholder: "Search LoRAs...",
                        itemLeading: { AnyView(LoRAThumbnailView(loraFile: $0.filename, size: 28)) }
                    )
                    .accessibilityIdentifier(accessibilityIdentifier)
                }

                if selection != nil {
                    Button {
                        selection = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.neuTextSecondary)
                    .padding(.top, 7)
                    .help("Remove LoRA")
                    .accessibilityIdentifier("\(accessibilityIdentifier)_clear")
                }

                Button {
                    Task { await assetManager.fetchAssets() }
                } label: {
                    if assetManager.isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(.plain)
                .foregroundColor(.neuTextSecondary)
                .padding(.top, 7)
                .disabled(assetManager.isLoading)
                .help("Reload the LoRA list from Draw Things")
                .accessibilityIdentifier("\(accessibilityIdentifier)_refresh")
            }

            if isUnknown {
                Label("Draw Things has no LoRA with this name", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundColor(.orange)
            } else if assetManager.loras.isEmpty {
                Text("Connect to Draw Things and reload to pick from its LoRAs")
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)
            }
        }
    }
}
