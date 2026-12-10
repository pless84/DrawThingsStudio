//
//  KeyboardShortcutsView.swift
//  DrawThingsStudio
//
//  Help → Keyboard Shortcuts (⌘/): every shortcut from `Shortcut.all`, by where it works.
//

import SwiftUI

struct KeyboardShortcutsView: View {
    static let windowID = "keyboard-shortcuts"

    @State private var searchText = ""

    private var groups: [(context: ShortcutContext, entries: [ShortcutEntry])] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return Shortcut.byContext }
        return Shortcut.byContext.compactMap { group in
            let matches = group.entries.filter {
                $0.title.localizedCaseInsensitiveContains(query)
                    || $0.display.localizedCaseInsensitiveContains(query)
                    || group.context.rawValue.localizedCaseInsensitiveContains(query)
            }
            return matches.isEmpty ? nil : (group.context, matches)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search shortcuts", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .padding(12)
                .accessibilityIdentifier("shortcuts.search")

            List {
                ForEach(groups, id: \.context) { group in
                    Section {
                        ForEach(group.entries) { entry in
                            row(entry)
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.context.rawValue)
                            if let note = group.context.note {
                                Text(note)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .textCase(nil)
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .accessibilityIdentifier("shortcuts.list")
        }
        .frame(minWidth: 440, idealWidth: 480, minHeight: 420, idealHeight: 640)
    }

    private func row(_ entry: ShortcutEntry) -> some View {
        HStack {
            Text(entry.title)
            Spacer(minLength: 16)
            Text(entry.display)
                .font(.system(.body, design: .rounded).monospaced())
                .foregroundColor(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.title)
        .accessibilityValue(entry.spoken)
    }
}

/// Help → Keyboard Shortcuts.
struct HelpCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .help) {
            Button(Shortcut.keyboardShortcuts.title) { openWindow(id: KeyboardShortcutsView.windowID) }
                .keyboardShortcut(Shortcut.keyboardShortcuts.keyboardShortcut)
        }
    }
}
