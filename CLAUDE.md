# CLAUDE.md

## AI Memory Vault
Before starting work, read the project context from the AI-Memory vault:
- `/Users/skeptict/Library/Mobile Documents/iCloud~md~obsidian/Documents/AI-Memory/context/user-profile.md`
- `/Users/skeptict/Library/Mobile Documents/iCloud~md~obsidian/Documents/AI-Memory/projects/draw-things-studio/`

---

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

DrawThingsStudio is a macOS native application (Swift/SwiftUI) that serves as a visual workflow builder for AI image generation. It generates StoryFlow-compatible JSON instruction files that can be executed in Draw Things.

**Platform:** macOS 14.0+
**Architecture:** SwiftUI + SwiftData + MVVM
**Current State:** Fully functional with HTTP and gRPC connectivity to Draw Things, workflow creation, LLM-assisted prompt enhancement, cloud model catalog, image metadata inspector, direct workflow execution, and Story Studio for visual narrative creation

## Build Commands

{
  "permissions": {
    "allow": ["Bash(*)", "Read(*)", "Write(*)", "WebFetch(*)"]
  }
}

```bash
# Build the project (requires Xcode)
xcodebuild -project DrawThingsStudio.xcodeproj -scheme DrawThingsStudio -configuration Debug build

# Build for release
xcodebuild -project DrawThingsStudio.xcodeproj -scheme DrawThingsStudio -configuration Release build

# Unit tests only (CI equivalent; UI tests run locally)
xcodebuild test -project DrawThingsStudio.xcodeproj -scheme DrawThingsStudio -destination 'platform=macOS' -only-testing:DrawThingsStudioTests
# Real compile errors: grep -E "\.swift:[0-9]+:[0-9]+: error|BUILD (SUCCEEDED|FAILED)" (other lines contain "error:" strings; -quiet prints false "failed with exit code 0")
# New .swift files need no project.pbxproj edits (file-system synchronized groups)
```

Open in Xcode for development: `open DrawThingsStudio.xcodeproj`

## Current Features (Working)

### Draw Things Connectivity
- **Dual Transport:** HTTP (port 7860) and gRPC (port 7859)
- **gRPC Client:** Uses [DT-gRPC-Swift-Client](https://github.com/euphoriacyberware-ai/DT-gRPC-Swift-Client) library
- **Image Generation:** Send prompts directly to Draw Things and receive generated images
- **Full Configuration:** All generation parameters (dimensions, steps, guidance, sampler, seed, model, shift, strength, LoRAs)
- **Image Gallery:** View, manage, and auto-save generated images with metadata

### Workflow Builder
- Visual instruction list with drag-and-drop reordering
- Inline editors for all instruction types (50+ types)
- JSON preview and export
- Copy to clipboard for pasting into Draw Things
- Import/export workflow JSON files
- Save workflows to library (SwiftData)

### Config Presets
- Import model configs from Draw Things JSON exports
- Searchable preset picker with type-to-filter (both Workflow Builder and Generate Image)
- Presets stored in SwiftData

### LLM Integration
- **Providers:** Ollama (port 11434), LM Studio (port 1234), Jan (port 1337)
- **Prompt Enhancement:** "Enhance" button with style picker (Creative, Artistic, Photorealistic, etc.)
- **Editable Styles:** Styles loaded from `~/Library/Application Support/DrawThingsStudio/enhance_styles.json`
- **Provider Selection:** Settings → LLM Provider (persisted in UserDefaults)

### Cloud Model Catalog
- Fetches official model list from [drawthingsai/community-models](https://github.com/drawthingsai/community-models) GitHub repo
- **Sources:** `models.txt` (curated) + `builtin.txt` (built-in) = ~400 models
- Auto-fetch on launch if cache is older than 24 hours; manual refresh available
- Cached in UserDefaults for offline use
- Combined with local Draw Things models (local shown first, no duplicates)

### Image Inspector
- Drag-and-drop PNG/JPG metadata reader
- Supports Draw Things, A1111/Forge, and ComfyUI metadata formats
- **Persistent history:** Saved to disk as PNG + JSON sidecars, restored on launch
- History persistence toggle in Settings > Interface (enabled by default)
- History timeline with hover states (max 50 entries)
- "Send to Generate" transfers metadata to Image Generation view
- Discord image URL support (downloads and inspects)

### UI Testing
- 63 XCUITest cases covering all views (7 test classes, single shared app launch per run)
- `SharedApp` singleton in `UITestsAppHelper.swift` — app launched once, never terminated mid-suite
- `UI_TESTING=1` launch environment bypasses keychain reads in `AppSettings` (prevents auth dialogs)
- Settings reset in `tearDownWithError()` to prevent test pollution
- Accessibility identifiers on all interactive elements

### DT Project Database Browser
- **Browse Draw Things project databases** (`.sqlite3` files) directly
- **FlatBuffer parsing:** Reads TensorHistoryNode blobs without external libraries
- **Thumbnail extraction:** Scans FlatBuffer blobs for JPEG SOI/EOI markers
- **Metadata extraction:** Prompt, negative prompt, model, dimensions, steps, guidance, seed, sampler, LoRAs, shift, seed mode, wall clock
- **3-column UI:** Project list | Thumbnail grid | Detail panel
- **Sandbox access:** NSOpenPanel + security-scoped bookmarks for folder access persistence
- **Pagination:** Loads 200 entries at a time with "Load More"
- **Search:** Filter by prompt, negative prompt, or model name

### Story Studio (Phase 1)
- **Visual Narrative System:** Create stories with consistent characters across scenes
- **Data Model:** StoryProject → StoryChapter → StoryScene, with StoryCharacter and StorySetting
- **Character Consistency:** Moodboard references, LoRA associations, prompt fragments, appearance variants
- **PromptAssembler:** Auto-composes prompts from art style + setting + characters + action + camera/mood
- **3-Column Layout:** Navigator (project tree) | Scene Editor | Preview & Generation
- **Character Editor:** Full identity, reference images, LoRA, moodboard weights, appearance variants
- **Scene Editor:** Setting picker, character presence with expression/pose/position, camera angle, mood, prompt overrides
- **Variant System:** Multiple generation attempts per scene, select best, approve scenes
- **Project Library:** Browse/manage story projects with detail panel

### Story Studio: Comic workflow
- **Import:** "New Comic from Story…" (`StoryImporter` / `StoryImportView`) turns pasted or file text into chapters, scenes, characters, structured dialogue (`StoryScene.dialogueLines`, JSON in `dialogueLinesJSON`) and narration, via the selected LLM provider
- **Add chapters:** "Add Chapters from Story…" (navigator Chapters header, File menu) runs the same import into the open project (`StoryImportSheet(target:)`): the project's cast is passed as `known`, so the draft lists only new characters/locations; `ImportDraft.appendChapters` adds chapters after the existing ones and reuses characters/settings by case-insensitive name
- **Generate & approve:** panel size hints (`full`/`half`/`quarter`/`wide`) set generation dimensions (`PanelSizing`); "Generate chapter" / "Generate all ungenerated" batch-generate scenes without variants; approve one variant per scene
- **Scenes | Comic switch** in the navigator header. Comic mode replaces the centre/right columns with `ComicLayoutView`: page thumbnails | WYSIWYG page editor | inspector
- **Auto-layout** (`ComicLayoutViewModel.autoLayoutChapter`) places approved, unplaced scenes onto new pages (templates in `ComicLayoutTemplates.swift`, planner in `ComicAutoLayout.swift`); never deletes user pages; idempotent. Unapproved scenes stay in the tray
- **Editing:** template picker, drag panels between slots (grip) or from the tray, drag to pan the crop, pinch/scroll/slider to zoom; balloons: drag to move, corner handle to resize, orange handle for the tail, double-click to edit text, kind picker in the inspector
- **`userEdited` balloons** are never touched automatically: re-layout and scene dialogue/narration edits (`StoryStudioViewModel.onSceneChanged` → `sceneDidChange`) rebuild only unedited balloons; unapproving a scene (or deleting its approved variant) keeps its placement, crop and edited balloons and renders a grey placeholder; placements are removed only by the user or when the scene is deleted. Blank dialogue lines get no balloon
- **Rendering:** one CoreGraphics renderer (`ComicPageRenderer`) draws the editor Canvas, thumbnails and exports, so the preview matches the output
- **Export:** PDF (vector lettering) or CBZ (JPEG pages + `ComicInfo.xml`, in-app `ZipWriter`) for the chapter or whole project, rendered off the main actor; saved via `NSSavePanel`, last folder remembered as a security-scoped bookmark (`dts.comicExportFolderBookmark`)
- **Project settings:** comic page size (US comic 6.625×10.25 in default, A4), export DPI (default 300), right-to-left reading (manga)
- **Scene editor:** structured dialogue editor (speaker picker, text, speech/thought/shout); legacy free-text dialogue shows read-only with a "Convert" button that splits `Name: text` lines
- **v1 scope notes:**
  - Cut from v1: the import option "target panels per page" (the LLM chooses panel count; auto-layout packs pages) and the page-size option "match panels" (only US comic and A4)
  - UI tests (`DrawThingsStudioUITests`) and the GUI end-to-end run (import → generate → approve → layout → export against a live Draw Things + LLM) are to be run locally; CI/agent runs cover unit tests and build-for-testing only

### Key Files
| File | Purpose |
|------|---------|
| `DTProjectDatabase.swift` | SQLite + FlatBuffer reader for Draw Things project databases |
| `DTProjectBrowserView.swift` | 3-column DT project browser UI |
| `DTProjectBrowserViewModel.swift` | DT project browser state management |
| `CloudModelCatalog.swift` | Fetches/caches cloud model catalog from GitHub |
| `DrawThingsAssetManager.swift` | Local + cloud model management, LoRA fetching |
| `DrawThingsGRPCClient.swift` | gRPC client implementing DrawThingsProvider |
| `DrawThingsHTTPClient.swift` | HTTP client for Draw Things API |
| `DrawThingsProvider.swift` | Protocol + shared types for Draw Things connectivity |
| `ImageGenerationView.swift` | Neumorphic UI for image generation |
| `ImageGenerationViewModel.swift` | State management for generation, model validation |
| `ImageInspectorView.swift` | PNG metadata inspector with drag-and-drop |
| `ImageInspectorViewModel.swift` | Inspector state, persistent history, clipboard operations |
| `ImageStorageManager.swift` | Auto-save generated images to sandboxed container |
| `AppSettings.swift` | Draw Things settings, createDrawThingsClient() factory |
| `NeumorphicStyle.swift` | Design system (colors, modifiers, hover states, components) |
| `ContentView.swift` | NavigationSplitView with neumorphic sidebar |
| `WorkflowBuilderView.swift` | Instruction list, inline editors, preset picker |
| `StoryDataModels.swift` | SwiftData models for Story Studio (Project, Character, Scene, etc.) |
| `PromptAssembler.swift` | Assembles prompts from characters + scenes + settings |
| `StoryStudioView.swift` | 3-column Story Studio main view |
| `StoryStudioViewModel.swift` | Story Studio state management |
| `CharacterEditorView.swift` | Character creation/editing with appearances |
| `SceneEditorView.swift` | Scene composition with characters, settings, camera |
| `StoryProjectLibraryView.swift` | Project browser for Library section |
| `StoryImporter.swift` / `StoryImportView.swift` | Story text → chapters/scenes/dialogue via LLM, review sheet |
| `ComicDataModels.swift` | `ComicPage`, `ComicPanelPlacement`, `ComicBalloon`, `DialogueLine`, `AppSchema` |
| `ComicLayoutTemplates.swift` | Built-in page templates (normalized slots, margins, gutters) |
| `ComicAutoLayout.swift` | Template choice per run of approved panels, balloon planning |
| `PanelSizing.swift` | Page inches/aspect, panel size hint → generation dimensions |
| `ComicPageRenderer.swift` | CoreGraphics page renderer (panels + balloons) for preview and export |
| `ComicExporter.swift` / `ZipWriter.swift` | PDF and CBZ export, stored ZIP writer |
| `ComicLayoutViewModel.swift` | Comic mode state: auto-layout, placement/balloon editing, export |
| `ComicLayoutView.swift` / `ComicLayoutView+Subviews.swift` | Comic mode UI: pages, Canvas page editor, inspector, tray |
| `AppCommands.swift` | Menu commands: View → Go to, section-aware File → New, Story / Comic / Character menus, command routing |
| `ShortcutCatalog.swift` / `KeyboardShortcutsView.swift` | All keyboard shortcuts; Help → Keyboard Shortcuts window |
| `AccessibilityText.swift` | VoiceOver wording for variants, panels and comic balloons |

## Architecture

### Core Components

| Component | File | Purpose |
|-----------|------|---------|
| App Entry | `DrawThingsStudioApp.swift` | SwiftData container, keyboard shortcuts, menu commands |
| Main Navigation | `ContentView.swift` | NavigationSplitView with sidebar (Create/Library/Settings) |
| Workflow Builder UI | `WorkflowBuilderView.swift` | Instruction list, inline editors, JSON preview |
| Workflow State | `WorkflowBuilderViewModel.swift` | Instructions array, selection, file I/O, validation |
| LLM Integration | `AIGenerationView.swift` | Provider connection UI, prompt generation |
| Settings | `AppSettings.swift` | UserDefaults-backed settings + SettingsView |

### Data Flow

```
User creates instructions in WorkflowBuilderView
    ↓
WorkflowBuilderViewModel manages state
    ↓
StoryflowInstructionGenerator converts to JSON
    ↓
StoryflowExporter outputs final JSON
    ↓
User copies to Draw Things' StoryflowPipeline.js
```

### LLM Provider Abstraction

`LLMProvider` protocol with implementations:
- `OllamaClient` - Ollama HTTP API (port 11434)
- `OpenAICompatibleClient` - LM Studio (port 1234), Jan (port 1337)

**Important:** When enhancing prompts, `WorkflowBuilderViewModel.enhancePrompt()` uses `AppSettings.shared.createLLMClient()` to get the currently selected provider.

### Persistence

- **SwiftData Models:** `SavedWorkflow`, `ModelConfig` (in `DataModels.swift`); Story Studio models in `StoryDataModels.swift`
- **Story Models:** `StoryProject`, `StoryCharacter`, `CharacterAppearance`, `StorySetting`, `StoryChapter`, `StoryScene`, `SceneCharacterPresence`, `SceneVariant`
- **User Settings:** `AppSettings.swift` (UserDefaults-backed)
- **Config Presets:** `ConfigPresetsManager.swift` (JSON file import/export)
- **Enhancement Styles:** `~/Library/Application Support/DrawThingsStudio/enhance_styles.json`
- **Generated Images:** PNG + JSON sidecars in `GeneratedImages/` (via `ImageStorageManager`)
- **Inspector History:** PNG + JSON sidecars in `InspectorHistory/` (via `ImageInspectorViewModel`, toggle in Settings)

### Instruction System

`WorkflowInstruction` wraps `InstructionType` enum with 50+ cases covering:
- Flow control: `note`, `loop`, `loopEnd`, `end`
- Prompts: `prompt`, `negativePrompt`, `config`, `generate`
- Canvas: `canvasClear`, `canvasLoad`, `canvasSave`, `moveScale`, `crop`
- Moodboard: `moodboardClear`, `moodboardAdd`, `moodboardWeights`
- Advanced: `depthExtract`, `faceZoom`, `removeBackground`, `inpaintTools`

**Generation triggers:** Only `canvasSave`, `loopSave`, and `generate` actually call Draw Things to produce images. The executor warns and disables the Execute button if a workflow has no generation trigger.

## Key Patterns

- **@MainActor ViewModels** - Thread-safe UI state management
- **@Query macros** - SwiftData queries in views
- **Focused values** - Keyboard shortcut coordination between views: `activeSection`, `sidebarSelection` and `characterStudioActions` via `focusedSceneValue`; view models (StoryFlow, Generate Image, Story, Comic) via `focusedSceneObject` / `@FocusedObject`. Never pass an `ObservableObject` as a focused value: menus then miss its `@Published` changes (StoryFlow's Move/Delete stayed disabled after selecting an instruction). State a menu command must show (e.g. the validation result) belongs in the view model as `@Published`, never in view `@State`
- **Shortcut catalog** - Every shortcut is a `ShortcutEntry` in `ShortcutCatalog.swift` (`Shortcut.*`). Menus bind keys from it, Help → Keyboard Shortcuts (⌘/, `KeyboardShortcutsView`) lists it, and `ShortcutCatalogTests` fails on two entries competing for the same keys. Add a shortcut there first
- **Shared keys** - Keys reused across sections (⌥⌘↑/↓, ⌘↩) are each one routed View-menu item (`SharedKey`, `CommandRouting.sharedKeyAction`) acting on the open section; section menus show those commands without keys. Never move one key between menu items (`.when`): SwiftUI updates a key equivalent only when its menu opens, and a stale (even disabled) copy swallows the key; plain keys (arrows, Space, Delete, Tab) only via `onKeyPress` on focused views, never as menu key equivalents. In `onKeyPress` compare `press.modifiers.held` (⌘⌥⌃⇧ only), never raw `press.modifiers`: arrow keys always carry numeric-pad/function bits
- **Accessibility** - Icon-only buttons get an `accessibilityLabel` matching their `.help`; VoiceOver wording for variants, panels and balloons lives in `AccessibilityText`; use `neuAnimation` / `neuWithAnimation` (not `.animation` / `withAnimation`) so Reduce Motion is respected; neumorphic button styles draw `NeuKeyboardFocusRing`
- **Narrow columns** - `HSplitView` shrinks columns to their `minWidth` when modes or sections switch; in a narrow column, stack unbounded text above its buttons instead of beside them, and give it a `lineLimit`
- **Hidden sections stay alive** - Workflow, Generate Image, Inspector and Story Studio are kept at opacity 0 (`ContentView`), so their in-view `.keyboardShortcut`s and focused values stay live; gate shortcuts on the selected section, never on whether the view exists
- **SwiftData tests** - in-memory `ModelContainer(for: AppSchema.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))` and `ModelContext`; insert objects before setting relationships (SwiftData on macOS 14 crashes otherwise). Tests using SwiftUI types (`KeyboardShortcut`) need `import SwiftUI`
- **Protocol-based LLM** - Swappable providers without UI changes
- **Singleton settings** - `AppSettings.shared` for global access

## File Organization

```
DrawThingsStudio/               # Main app target
├── *App.swift                  # Entry point
├── ContentView.swift           # NavigationSplitView (sidebar + detail views)
├── WorkflowBuilder*.swift      # Core builder (View + ViewModel)
├── ImageGeneration*.swift      # Image generation (View + ViewModel)
├── ImageInspector*.swift       # PNG metadata inspector (View + ViewModel)
├── AIGeneration*.swift         # LLM integration
├── Storyflow*.swift            # JSON export + execution pipeline
├── DrawThingsProvider.swift    # Protocol for Draw Things connectivity
├── DrawThingsHTTPClient.swift  # HTTP transport
├── DrawThingsGRPCClient.swift  # gRPC transport
├── DrawThingsAssetManager.swift # Model/LoRA fetching + cloud integration
├── CloudModelCatalog.swift     # Cloud model catalog from GitHub
├── *Client.swift               # LLM HTTP clients (Ollama, OpenAI-compatible)
├── NeumorphicStyle.swift       # Design system (colors, modifiers, hover states)
├── SearchableDropdown.swift    # Reusable dropdown components
├── ConfigPresetsManager.swift  # Model config management
├── DataModels.swift            # SwiftData models
├── AppSettings.swift           # Preferences + SettingsView
├── LLMProvider.swift           # Protocol + PromptStyleManager
├── DTProjectDatabase.swift     # SQLite + FlatBuffer reader for DT project databases
├── DTProjectBrowser*.swift     # DT project browser (View + ViewModel)
├── StoryDataModels.swift       # Story Studio SwiftData models
├── PromptAssembler.swift       # Prompt assembly engine
├── StoryStudio*.swift          # Story Studio (View + ViewModel)
├── CharacterEditorView.swift   # Character creation/editing sheet
├── SceneEditorView.swift       # Scene composition editor
└── StoryProjectLibraryView.swift # Story project browser

DrawThingsStudioUITests/        # UI test suite (64 tests)
├── NavigationTests.swift
├── SettingsTests.swift
├── WorkflowBuilderTests.swift
├── GenerateImageTests.swift
├── ImageInspectorTests.swift
├── SavedWorkflowsTests.swift
├── TemplatesTests.swift
├── ConfigPresetsTests.swift
└── AIGenerationTests.swift
```

## Adding New Instructions

1. Add case to `InstructionType` enum in `WorkflowInstruction.swift`
2. Add editor component in `WorkflowBuilderView.swift`
3. Add JSON generation in `StoryflowInstructionGenerator.swift`
4. Update validation in `StoryflowValidator.swift` if needed

## Adding New LLM Providers

1. Create new class conforming to `LLMProvider` protocol
2. Implement required methods: `generateText`, `listModels`, `checkConnection`
3. Add case to `LLMProviderType` enum in `LLMProvider.swift`
4. Update provider selection UI in `AppSettings.swift`

---

## Draw Things Connectivity

### Transport Options
| Transport | Port | Library | Features |
|-----------|------|---------|----------|
| HTTP | 7860 | URLSession | Simple, works with shared secret auth |
| gRPC | 7859 | DT-gRPC-Swift-Client | TLS, binary tensors, streaming |

### gRPC Implementation (Working)
Uses [DT-gRPC-Swift-Client](https://github.com/euphoriacyberware-ai/DT-gRPC-Swift-Client) v1.2.2:
- **Dependencies:** grpc-swift 1.27.1, swift-protobuf 1.33.3, flatbuffers 25.9.23
- **TLS:** Enabled by default, handles Draw Things self-signed certs
- **Tensor Decoding:** DTTensor format with Float16 RGB data
- **Samplers:** 19 sampler types mapped from string names

### Key Files
| File | Purpose |
|------|---------|
| `DrawThingsProvider.swift` | Protocol + shared types (DrawThingsGenerationConfig, GenerationProgress) |
| `DrawThingsHTTPClient.swift` | HTTP implementation using URLSession |
| `DrawThingsGRPCClient.swift` | gRPC wrapper around DrawThingsClient |
| `ImageStorageManager.swift` | Saves images to sandboxed container (see note below) |
| `CloudModelCatalog.swift` | Fetches/caches cloud model catalog from GitHub |

### Configuration Mapping
```swift
DrawThingsGenerationConfig → DrawThingsConfiguration (gRPC)
- width/height → Int32
- sampler (string) → SamplerType enum
- loras → [LoRAConfig]
- seedMode → Int32 (0=Legacy, 1=TorchCPU, 2=ScaleAlike, 3=NvidiaTorch)
```

---

## Known Issues & Notes

### Headless gRPCServerCLI
Run Draw Things' `gRPCServerCLI-macOS` with `--no-flash-attention`, or generations come back as noise. Started from launchd it needs Full Disk Access to read Draw Things' models, and custom models need `custom.json` / `custom_lora.json` visible in its `Documents/Models`.

### Testing in the running app
- A Debug build uses the same sandbox container as the installed app (same bundle ID), so it shows the user's real projects even with a different `HOME`: don't approve, generate, delete or auto-layout while testing
- Menu key equivalents (⌘1, ⌥⌘↓ …) fire only while the app is frontmost; keys sent to a background window reach focused views but not menus
- Launch with `open -n --env …` (not the binary directly) so the menu bar is reachable by automation
- macOS localizes key equivalents to the keyboard layout (on Danish ⌘/ shows as ⌘´), so the menu can differ from `ShortcutEntry.display`
- Debugging a menu key: log `NSApp.mainMenu` items' `keyEquivalent` / `isEnabled` from a temporary `NSEvent.addLocalMonitorForEvents(matching: .keyDown)` with an os `Logger`, read via `/usr/bin/log show --predicate 'subsystem == "…"'` (zsh's `log` builtin shadows it). Don't open menus while reproducing: opening one refreshes its items and hides the bug
- Navigation that saves: ⌥⌘← / ⌥⌘→ store the selected variant, and opening a story project bumps `modifiedAt` (it reorders Recent Projects); put a variant back by stepping the other way
- Computer use: the background `app_menu` refuses items whose key looks like a clipboard key (Validate ⇧⌘V), so press those keys with full-screen control. Full-screen tools are refused while the session still holds an app window, so call `app_release` first. Background `app_type` can't write `ArtStyleField` (Project Settings → Art Style): click it with full-screen control, ⌘A, type, Tab. Multi-line `TextEditor`s (negative prompt) take `app_type` with `mode: replace`
- Check a key that changes data (⌘↩, ⇧⌘A …) without pressing it: open its menu and read the item's title and enabled state (shared keys are under View; section items are disabled until their section is open). The accessibility tree doesn't expose whether a SwiftUI button is disabled

### Sandboxed Storage Location
The app is sandboxed. All file-based storage is under the container:
```
~/Library/Containers/tanque.org.DrawThingsStudio/Data/Library/Application Support/DrawThingsStudio/
├── GeneratedImages/    # Generated image PNGs + JSON metadata sidecars
├── InspectorHistory/   # Persisted inspector history PNGs + JSON sidecars
├── WorkflowOutput/     # Workflow execution output (canvasSave destination)
└── enhance_styles.json # Custom prompt enhancement styles
```
NOT at `~/Library/Application Support/DrawThingsStudio/`. This is expected macOS sandbox behavior.
- SwiftData store: `…/Data/Library/Application Support/DrawThingsStudio.store` (beside that folder, not `default.store`); inspect it read-only with `sqlite3 -readonly "file:<path>?mode=ro"` (tables `ZSTORYPROJECT`, …)
  - Edits made in the app reach the file only on autosave, which can take a while: poll with an until-loop before deciding an edit didn't save
- UserDefaults: `…/Data/Library/Preferences/tanque.org.DrawThingsStudio.plist`, shared by Debug builds even with `CFFIXED_USER_HOME`; read with `defaults read <plist> <key>`, but change settings through the running app's UI, not `defaults write` (the app's cached values overwrite it)

### gRPC Model Browsing
When gRPC returns 0 models, the user needs to enable "Enable Model Browsing" in Draw Things settings. The app now shows this hint in the error message.

### Vision Models Return Empty
If using a vision-language model (e.g., `qwen3-vl`) for text-only prompt enhancement, it returns empty. The app now shows: "Model returned empty response. If using a vision model (VL), try a text-only model instead."

### Enhancement Style "Edit Styles"
Opens the JSON file in the default editor (BBEdit, TextEdit, etc.). User can add custom styles following the format in the file.

### Config Preset Model Field
Fixed: Selecting a preset now populates the Model field via `editModel = preset.modelName` in `loadFromPreset()`.

---

## Next Steps (Roadmap)

### Completed
- ~~Image Metadata Reading~~ - Image Inspector reads Draw Things, A1111, ComfyUI metadata
- ~~Cloud Model Catalog~~ - Models fetched from Draw Things GitHub repo
- ~~Direct StoryFlow Execution~~ - Run workflows directly via Draw Things API
- ~~Story Studio Phase 1~~ - Projects, characters, settings, scenes, prompt assembly, generation, variants
- ~~Story Studio Phase 2 batch generation~~ - Generate chapter / all ungenerated with "Panel n of N" progress
- ~~Story Studio Phase 5 PDF/CBZ~~ - Comic page renderer with balloons, PDF and CBZ export

### Story Studio Phase 2: Narrative Structure + Batch Generation
- Chapters with reordering
- ~~Generate entire chapters with one click, progress tracking~~ (done: comic workflow)

### Story Studio Phase 3: Character Appearances + Development
- Multiple appearances per character timeline, appearance-specific reference generation

### Story Studio Phase 4: LLM-Assisted Story Development
- Story outline generation, character sheet generation, dialogue writing, prompt optimization

### Story Studio Phase 5: Export Formats
- ~~Comic page renderer, PDF export~~ (done: comic workflow, plus CBZ)
- Storyboard renderer, image sequence export

### Other Phases
1. **Image Evaluation via LLM** - Connect vision-capable LLMs (LLaVA, Qwen-VL) via Ollama for quality assessment
2. **Conditional Logic** - If/else branching based on image analysis
3. **Batch Processing** - Queue multiple workflows, parameter sweeps
4. **Shortcuts Integration** - Expose workflows to macOS Shortcuts

---

## Direct StoryFlow Execution

### Overview
Direct execution allows running StoryFlow workflows without exporting to Draw Things scripts. The executor translates instructions to Draw Things API calls where possible.

### Supported Instructions

**Fully Supported:**
| Instruction | Behavior |
|-------------|----------|
| `note` | Skipped (no-op) |
| `loop`, `loopEnd` | Client-side iteration |
| `end` | Stops execution |
| `prompt`, `negativePrompt` | Sets generation parameters |
| `config` | Merges with current config |
| `frames` | Sets frame count |
| `canvasLoad` | Loads image from working directory |
| `canvasSave` | Triggers generation and saves result |
| `generate` | Triggers generation without saving to disk |
| `loopLoad`, `loopSave` | Iterates over folder files |

**Partially Supported:**
| Instruction | Limitation |
|-------------|------------|
| `maskLoad` | Loads mask but requires generation trigger |
| `moodboardAdd` | Tracks image but API doesn't use moodboard |
| `inpaintTools` | Only strength setting applied |

**Not Supported (Skipped):**
- Canvas manipulation: `canvasClear`, `moveScale`, `adaptSize`, `crop`
- Moodboard operations: All moodboard instructions
- Mask operations: `maskClear`, `maskGet`, `maskBackground`, `maskForeground`, `maskBody`, `maskAsk`
- Depth/Pose: All depth and pose instructions
- AI features: `removeBackground`, `faceZoom`, `askZoom`, `xlMagic`

### Key Files
| File | Purpose |
|------|---------|
| `StoryflowExecutor.swift` | Core execution engine with state management |
| `WorkflowExecutionViewModel.swift` | ViewModel for execution UI |
| `WorkflowExecutionView.swift` | Execution progress UI |

### Execution Flow
```
Instructions → StoryflowExecutor
                    ↓
              ExecutionState (canvas, mask, config, prompt)
                    ↓
              canvasSave/generate triggers generation
                    ↓
              DrawThingsProvider (HTTP/gRPC)
                    ↓
              Generated images saved to WorkflowOutput/ (canvasSave) or displayed (generate)
```

---

## Session History Summary

### Session 1
- Fixed config preset model field population
- Added searchable config preset dropdown
- Fixed LLM provider selection (was hardcoded to Ollama)
- Added editable enhancement styles with PromptStyleManager
- Added empty response handling for vision models
- Created README.md

### Session 2 (Jan 21, 2026)
- Attempted manual gRPC setup - hit Swift 6 concurrency issues
- Reverted to last working commit

### Session 3 (Jan 24-26, 2026)
- Implemented HTTP connectivity to Draw Things (port 7860)
- Created DrawThingsHTTPClient, ImageStorageManager, ImageGenerationView/ViewModel
- Added Image Generation UI with gallery

### Session 4 (Jan 26, 2026)
- Applied neumorphic design system across entire app
- Created NeumorphicStyle.swift with colors, modifiers, components
- Updated all views with warm beige theme

### Session 5 (Jan 26, 2026)
- **Successfully integrated gRPC** using DT-gRPC-Swift-Client library
- Added package dependency via SPM
- Created DrawThingsGRPCClient.swift wrapper
- Both HTTP and gRPC transports now working
- Updated README.md with comprehensive features and roadmap

### Session 6 (Jan 27, 2026)
- **Implemented Direct StoryFlow Execution**
- Created `StoryflowExecutor.swift` - Core execution engine with state management
- Created `WorkflowExecutionViewModel.swift` - ViewModel for execution tracking
- Created `WorkflowExecutionView.swift` - Execution UI with progress and generated images
- Added "Execute" button to WorkflowBuilderView toolbar
- Analyzed Draw Things API capabilities (HTTP and gRPC)
- Documented supported/unsupported instructions for direct execution

### Session 7 (Feb 7-8, 2026)
- **QA & Testing:** Created 64 XCUITest cases covering all views
- **Bug Fixes:** Model validation, settings reset in test teardown
- **Image Persistence:** Verified working in sandboxed container path
- **UX Polish:** Applied NeumorphicIconButtonStyle to all toolbar icon buttons
- **Cloud Model Catalog:** Fetches ~400 models from Draw Things GitHub repo
- **App Icon:** Added puppy-with-palette icon at all macOS sizes
- **UI Improvements:** Save Canvas path clarity, gRPC "Enable Model Browsing" hint

### Session 8 (Feb 8, 2026)
- **Searchable Config Preset Dropdown:** Replaced standard Picker in Generate Image with searchable neumorphic dropdown matching model/sampler style
- **Persistent Inspector History:** Inspector history now survives app restarts via PNG + JSON sidecar files in `InspectorHistory/` directory
- **Persistence Toggle:** Added "Persist Inspector history" toggle in Settings > Interface (enabled by default)

### Session 9 (Feb 10, 2026)
- **Story Studio Phase 1:** Complete visual narrative system
- Created `StoryDataModels.swift` — 8 SwiftData models: StoryProject, StoryCharacter, CharacterAppearance, StorySetting, StoryChapter, StoryScene, SceneCharacterPresence, SceneVariant
- Created `PromptAssembler.swift` — Assembles prompts from art style + setting + characters + action + camera/mood; collects moodboard refs and LoRAs
- Created `StoryStudioView.swift` — 3-column layout (Navigator | Scene Editor | Preview & Generation) with project picker
- Created `StoryStudioViewModel.swift` — Full state management: project/chapter/scene CRUD, character/setting management, prompt assembly, generation, variant management
- Created `CharacterEditorView.swift` — Character identity, reference images, LoRA/moodboard consistency tools, appearance variants
- Created `SceneEditorView.swift` — Setting picker, character presence with expression/pose/position, camera angles, mood, prompt overrides, config overrides
- Created `StoryProjectLibraryView.swift` — Project browser with detail panel showing stats, chapters, generation defaults
- Integrated into `ContentView.swift` (new sidebar items: Story Studio, Story Projects) and `DrawThingsStudioApp.swift` (registered 8 new SwiftData models)

### Session 10 (Feb 11, 2026)
- **Generate Image instruction:** New `generate` instruction type triggers Draw Things generation without saving to disk (result stored on canvas and shown in image panel)
- **Missing trigger warning:** Execution preview shows orange warning banner when workflow has no generation trigger (`canvasSave`, `loopSave`, or `generate`); Execute button disabled with tooltip
- **Workflow output path fix:** Default working directory changed from `~/Pictures` (not writable in sandbox) to `Application Support/DrawThingsStudio/WorkflowOutput/`

### Session 11 (Feb 13, 2026)
- **Image Inspector as default:** Image Inspector is now the default sidebar item (was Workflow Builder); reordered sidebar buttons accordingly
- **DT Project Database Browser:** New 3-column browser for Draw Things `.sqlite3` project databases
  - Created `DTProjectDatabase.swift` — SQLite3 C API reader with manual FlatBuffer parsing (no external FlatBuffer library)
  - Created `DTProjectBrowserViewModel.swift` — State management with security-scoped bookmark persistence, pagination, search
  - Created `DTProjectBrowserView.swift` — Neumorphic 3-column layout: project list, thumbnail grid, detail panel
  - Parses `tensorhistorynode` FlatBuffer blobs for prompts, model, dimensions, steps, guidance, seed, sampler, LoRAs, shift, wall_clock
  - Extracts JPEG thumbnails from `thumbnailhistoryhalfnode` blobs via SOI/EOI marker scanning
  - Sandbox folder access via NSOpenPanel with security-scoped bookmarks stored in UserDefaults
  - Added `SidebarItem.projectBrowser` in Library section

### Session 12 (Feb 14, 2026)
- **External drive support for DT Project Browser:**
  - Added `com.apple.security.files.bookmarks.app-scope` entitlement for persistent bookmark access
  - Multiple folder bookmarks — browse projects from local and external drives simultaneously
  - SQLite `immutable=1` URI fallback for exFAT/FAT32/NTFS/read-only volumes (WAL mode workaround)
  - Automatic migration from legacy single-bookmark to array-based storage
  - Folder sections with remove buttons, unavailable volume warnings
  - Proper `startAccessingSecurityScopedResource()` / `stopAccessingSecurityScopedResource()` lifecycle
  - Error messages for ejected drives and database open failures
- **DT Project Browser action buttons:** Copy Config, Copy All, Send to Generate Image (matching Image Inspector)
- **DT-gRPC-Swift-Client remote dependency:** Switched from local SPM path to remote GitHub dependency; forked to `skeptict/DT-gRPC-Swift-Client` v1.2.3 with model family fix
- **Workflow Builder tooltips:** Added `.help()` descriptive tooltips to all toolbar icon buttons (Open, AI Generate, Add, Templates, Save to Library, Preview, Execute, Copy, Save, Export)
- **README updates:** Comprehensive refresh with all features, external drive support, DT-gRPC-Swift-Client and dtm acknowledgments

### Session 13 (Feb 17, 2026)
- **img2img Support in Generate Image:** Source image drop zone + file picker + thumbnail preview with clear button; HTTP `denoising_strength` fix; gRPC passes `sourceImage` through generation pipeline
- **Expanded Metadata Panel:** Generate Image detail view now shows all saved config fields (model, sampler, seed, dimensions, steps, guidance, shift, strength, gamma, resolution flags, LoRAs, negative prompt, timestamp) in 3-column LazyVGrid
- **Configurable Default Opening View:** Settings > Interface "Default View" picker; `AppSettings.defaultSidebarItem` (UserDefaults); `ContentView` reads it on init
- **Generate button moved above config section** in Generate Image view for better workflow
- **XCUITest architecture overhaul:**
  - Replaced per-test `app.launch()` pattern with `SharedApp` singleton (`UITestsAppHelper.swift`) — app launched exactly once per test run, eliminating PID exhaustion from 64 rapid launches
  - Gutted `DrawThingsStudioUITests.swift` and `DrawThingsStudioUITestsLaunchTests.swift` (removed `testLaunchPerformance` / `testLaunch` that caused 5+2 extra launches)
  - All 7 test classes converted to `SharedApp.launchOnce()` + `setUpWithError()` navigation pattern
  - **Keychain bypass:** `app.launchEnvironment["UI_TESTING"] = "1"` + `AppSettings.init()` skips keychain reads and migration when testing — prevents macOS authorization dialogs from blocking test startup
  - Added `testDefaultViewPickerExists` and img2img tests (`testSourceImageDropZoneExists`, `testClearSourceImageButtonNotVisibleByDefault`)
  - Full suite now runs 63 tests; 10 known intermittent failures remain (navigation timeouts, state pollution between tests)
