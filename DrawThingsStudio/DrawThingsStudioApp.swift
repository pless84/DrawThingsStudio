//
//  DrawThingsStudioApp.swift
//  DrawThingsStudio
//
//  Created by skeptict on 1/14/26.
//

import SwiftUI
import SwiftData

// MARK: - Focused Values

struct FocusedWorkflowKey: FocusedValueKey {
    typealias Value = WorkflowBuilderViewModel
}

extension FocusedValues {
    var workflowViewModel: WorkflowBuilderViewModel? {
        get { self[FocusedWorkflowKey.self] }
        set { self[FocusedWorkflowKey.self] = newValue }
    }
}

// MARK: - App

@main
struct DrawThingsStudioApp: App {
    var sharedModelContainer: ModelContainer = {
        // Schema versioning strategy:
        //
        // currentSchemaVersion — bumped on every schema change (additive or destructive).
        //   Used to detect first-launch with a new version.
        //
        // lastDestructiveVersion — bumped ONLY when the change requires wiping the store
        //   (e.g. removing a column, changing a type, adding @Attribute(.unique)).
        //   Additive changes (new fields with defaults) do NOT need a wipe; SwiftData
        //   handles them automatically via CoreData lightweight migration.
        //   On macOS 14 (SwiftData 1.0), the wipe guards against stale SQLite UNIQUE
        //   index constraints left by removed @Attribute(.unique) attributes.
        //
        // History:
        //   v1–v2: various early schema changes
        //   v3: switched to explicit store URL
        //   v4: added SceneVariant.isApproved (additive — no wipe needed)
        //   v5: comic models + scene dialogue lines (additive)
        //   v6: Character Studio — StoryCharacter.isInLibrary / libraryCharacterId (additive)
        let currentSchemaVersion = 6
        let lastDestructiveVersion = 3  // last version that required a store wipe
        let schemaVersionKey = "dts.schemaVersion"

        let schema = AppSchema.schema  // model list lives in ComicDataModels.swift (shared with tests)

        // Naming the configuration pins the store filename to
        // "DrawThingsStudio.store" so the migration path is predictable —
        // without a name SwiftData may derive a different path across schema
        // versions, causing the guard to delete the wrong file.
        let modelConfiguration = ModelConfiguration(
            "DrawThingsStudio", schema: schema, isStoredInMemoryOnly: false)

        let storedVersion = UserDefaults.standard.integer(forKey: schemaVersionKey)
        if storedVersion < lastDestructiveVersion {
            // Wipe only for destructive schema changes — removes stale constraints
            // and incompatible table structures. Additive changes (new columns with
            // defaults) are left to SwiftData's automatic lightweight migration.
            let storeURL = modelConfiguration.url
            let appSupport = storeURL.deletingLastPathComponent()
            let fm = FileManager.default
            let candidates: [URL] = [
                storeURL,
                appSupport.appendingPathComponent("default.store"),
            ]
            for base in candidates {
                for suffix in ["", "-shm", "-wal"] {
                    try? fm.removeItem(at: URL(fileURLWithPath: base.path + suffix))
                }
            }
            // Signal BackupCoordinator to restore from JSON backup on next launch
            UserDefaults.standard.set(true, forKey: "dts.needsBackupRestore")
        }
        if storedVersion < currentSchemaVersion {
            UserDefaults.standard.set(currentSchemaVersion, forKey: schemaVersionKey)
        }

        do {
            return try ModelContainer(for: schema, configurations: [modelConfiguration])
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(sharedModelContainer)
        .commands {
            SidebarCommands()
            NavigationCommands()
            FileCommands()
            WorkflowCommands()
            StoryCommands()
            HelpCommands()
        }

        Window("Keyboard Shortcuts", id: KeyboardShortcutsView.windowID) {
            KeyboardShortcutsView()
        }
        .windowResizability(.contentMinSize)

        #if os(macOS)
        Settings {
            SettingsView()
        }
        #endif
    }
}

// MARK: - Workflow Commands

/// Edit and Workflow menu items for StoryFlow. New/Open/Save are in `FileCommands`.
struct WorkflowCommands: Commands {
    @FocusedValue(\.workflowViewModel) private var focusedViewModel
    @FocusedValue(\.activeSection) private var section

    /// The workflow view model, only while StoryFlow is the open section.
    private var viewModel: WorkflowBuilderViewModel? {
        CommandRouting.workflowCommandsEnabled(in: section) ? focusedViewModel : nil
    }

    var body: some Commands {
        // Edit menu additions
        CommandGroup(after: .pasteboard) {
            Divider()

            // No key equivalent: a menu shortcut would also fire while typing in an
            // instruction's editor. The Delete key works on the focused list (onDeleteCommand).
            Button("Delete Instruction") {
                viewModel?.deleteSelectedInstruction()
            }
            .disabled(viewModel?.hasSelection != true)

            Button("Duplicate Instruction") {
                viewModel?.duplicateSelectedInstruction()
            }
            .keyboardShortcut(Shortcut.duplicateInstruction.keyboardShortcut)
            .disabled(viewModel?.hasSelection != true)

            Divider()

            Button("Move Up") {
                viewModel?.moveSelectedUp()
            }
            // ⌥⌘↑/↓ also step through panels, pages and characters elsewhere: bound only in StoryFlow.
            .keyboardShortcut(.when(viewModel != nil, Shortcut.moveUp))
            .disabled(viewModel?.hasSelection != true)

            Button("Move Down") {
                viewModel?.moveSelectedDown()
            }
            .keyboardShortcut(.when(viewModel != nil, Shortcut.moveDown))
            .disabled(viewModel?.hasSelection != true)
        }

        // Workflow menu
        CommandMenu("Workflow") {
            Button("Validate") {
                _ = viewModel?.validate()
            }
            .keyboardShortcut(Shortcut.validate.keyboardShortcut)
            .disabled(viewModel?.instructions.isEmpty ?? true)

            Button("Copy JSON to Clipboard") {
                viewModel?.copyToClipboard()
            }
            .keyboardShortcut(Shortcut.copyJSON.keyboardShortcut)
            .disabled(viewModel?.instructions.isEmpty ?? true)

            Divider()

            Menu("Add Instruction") {
                Button("Note") { viewModel?.addInstruction(.note("")) }
                Button("Prompt") { viewModel?.addInstruction(.prompt("")) }
                Button("Negative Prompt") { viewModel?.addInstruction(.negativePrompt("")) }
                Button("Config") { viewModel?.addInstruction(.config(DrawThingsConfig())) }

                Divider()

                Button("Loop") { viewModel?.addInstruction(.loop(count: 5, start: 0)) }
                Button("Loop End") { viewModel?.addInstruction(.loopEnd) }

                Divider()

                Button("Clear Canvas") { viewModel?.addInstruction(.canvasClear) }
                Button("Load Canvas") { viewModel?.addInstruction(.canvasLoad("")) }
                Button("Save Canvas") { viewModel?.addInstruction(.canvasSave("output.png")) }
            }
            .disabled(viewModel == nil)

            Divider()

            Button("Clear All Instructions") {
                viewModel?.clearAllInstructions()
            }
            .disabled(viewModel?.instructions.isEmpty ?? true)
        }
    }
}
