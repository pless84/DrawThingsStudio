# Comic Workflow Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn a pasted SpicyWriter story into a Story Studio project, generate and approve panels with Draw Things, lay the approved panels out on comic pages with app-rendered lettering, and export the result as PDF or CBZ.

**Architecture:**
- Pure, testable cores do the logic: story chunking and LLM-JSON parsing, layout templates and auto-layout, the page renderer, and the ZIP/PDF writers. Each lives in its own file.
- Thin SwiftUI views and `@MainActor` view models sit on top.
- New SwiftData models (`ComicPage`, `ComicPanelPlacement`, `ComicBalloon`) hang off `StoryChapter`. They are additive only, so there is no store wipe.
- One CoreGraphics renderer draws both the on-screen preview and the export.

**Tech Stack:** Swift 5 / SwiftUI / SwiftData (macOS 14), CoreGraphics + CoreText, PDFKit-free CG PDF context, XCTest. No new packages.

**Spec:** `docs/superpowers/specs/2026-12-06-comic-workflow-design.md`

## Global Constraints

- macOS 14.0+. View models are `@MainActor final class … : ObservableObject`. UI uses the neumorphic components in `NeumorphicStyle.swift`.
- **No new third-party dependencies.** PDF uses `CGContext(consumer:mediaBox:)`. CBZ uses the in-app `ZipWriter` (store method, no compression).
- **The app is sandboxed.** Every export goes through `NSSavePanel`. Never spawn `zip`/`ditto`.
- **SwiftData changes are additive only.** Every new stored property is optional or has a default in its declaration. Bump `currentSchemaVersion` to 5 and keep `lastDestructiveVersion = 3`.
- **Insert into the ModelContext before setting relationships.** SwiftData 1.0 crashes otherwise (see the comment in `StoryStudioViewModel.generateScene()`).
- **LLM:** use `AppSettings.shared.createLLMClient()`, never a hard-coded provider. Code takes `any LLMProvider` so tests can inject a fake.
- **No content filtering.** Story text goes only to the configured local LLM and Draw Things.
- `panelSizeHint` values are exactly `full`, `half`, `quarter`, `wide`. Treat nil as `full` (this matches `SceneEditorView`).
- Panel image aspect from the hint: `full` → project page aspect; `wide` → 2.5:1; `half` → 4:3; `quarter` → 1:1. Snap both sides to multiples of 64, keeping the longest side equal to `max(project.outputWidth, project.outputHeight)`.
- Comic negative-prompt default: `text, speech bubble, watermark, letters`.
- Page sizes: `usComic` = 6.625×10.25 in (default), `a4` = 8.27×11.69 in. Default DPI is 300.
- CBZ pages are named `0001.jpg`, `0002.jpg`, … (JPEG quality 0.9) plus `ComicInfo.xml`. When reading right-to-left, `<Manga>YesAndRightToLeft</Manga>`.
- Build: `xcodebuild -project DrawThingsStudio.xcodeproj -scheme DrawThingsStudio -configuration Debug build`
- Unit tests: `xcodebuild test -project DrawThingsStudio.xcodeproj -scheme DrawThingsStudio -destination 'platform=macOS' -only-testing:DrawThingsStudioTests/<Class>`

## Review Focus

1. **The LLM returns prose, fenced JSON, trailing commas, or truncated JSON.** Expected: strip fences and extract the outermost `{…}`, retry once with the parse error, then show a readable error. Never crash, never create a half project. *(Task 4: `testParsesFencedJSON`, `testRetriesOnceThenThrows`)*
2. **The story is longer than the local model's context.** Expected: chunk on chapter headings, else at about 6,000 characters on paragraph boundaries. Every chunk is processed and the panels stay in order. *(Task 4: `testChunksLongStoryOnParagraphs`, `testChunksOnChapterHeadings`)*
3. **A speaker's name in the dialogue doesn't exactly match the cast** (different case, first name only). Expected: case-insensitive match, then match on the first word. An unmatched speaker keeps `speakerName` with a nil character ID and still gets a balloon. *(Task 4: `testSpeakerMatchingIsLenient`)*
4. **Balloon text is too long for its panel.** Expected: the font shrinks down to a 7pt minimum, then the balloon grows (up to 60% of the panel height). Text is never silently dropped. *(Task 8: `testLongTextShrinksThenGrowsBalloon`)*
5. **An approved variant's image file is missing on disk, or the export contains special characters.** Expected: a grey placeholder panel is drawn and the export still completes. `&`, `<` and non-ASCII in titles are XML-escaped in `ComicInfo.xml`, and filenames stay ASCII. *(Task 9: `testMissingImageRendersPlaceholder`, `testComicInfoEscapesXML`)*

---

## File Structure

| File | Responsibility |
|---|---|
| `DrawThingsStudioTests/` (new target) | Unit tests, hosted by the app with `@testable import DrawThingsStudio` |
| `DrawThingsStudio/StoryDataModels.swift` (modify) | `StoryScene.dialogueLinesJSON`, `StoryProject` comic settings, `StoryChapter.pages` |
| `DrawThingsStudio/ComicDataModels.swift` | `DialogueLine`, `BalloonKind`, `ComicPage`, `ComicPanelPlacement`, `ComicBalloon` |
| `DrawThingsStudio/SwiftDataBackupManager.swift` (modify) | Backup/restore for the new fields and models |
| `DrawThingsStudio/StoryImporter.swift` | Chunking, LLM prompts, JSON parsing, `ImportDraft`, materializing a project |
| `DrawThingsStudio/StoryImportView.swift` | Input sheet and review sheet |
| `DrawThingsStudio/PanelSizing.swift` | Hint → aspect → Draw Things dimensions |
| `DrawThingsStudio/StoryStudioViewModel.swift` (modify) | Shared single-scene generation, plus chapter/all batch generation |
| `DrawThingsStudio/ComicLayoutTemplates.swift` | Template geometry |
| `DrawThingsStudio/ComicAutoLayout.swift` | Template selection and balloon auto-placement (pure) |
| `DrawThingsStudio/ComicPageRenderer.swift` | `RenderablePage` value type and CoreGraphics drawing |
| `DrawThingsStudio/ZipWriter.swift` | Minimal stored-ZIP writer with CRC-32 |
| `DrawThingsStudio/ComicExporter.swift` | PDF and CBZ export, `ComicInfo.xml` |
| `DrawThingsStudio/ComicLayoutViewModel.swift`, `ComicLayoutView.swift` | The Comic tab |
| `DrawThingsStudio/StoryStudioView.swift` (modify) | Scenes/Comic mode switch, import entry point |

---

### Task 1: Unit test target

**Files:**
- Modify: `DrawThingsStudio.xcodeproj/project.pbxproj`, and the shared scheme `DrawThingsStudio.xcodeproj/xcshareddata/xcschemes/DrawThingsStudio.xcscheme` (create it from Xcode's auto-generated scheme if it doesn't exist)
- Create: `DrawThingsStudioTests/SmokeTests.swift`

**Interfaces:**
- Produces: target `DrawThingsStudioTests` (bundle id `tanque.org.DrawThingsStudioTests`), using a `PBXFileSystemSynchronizedRootGroup` on the `DrawThingsStudioTests` folder. `TEST_HOST = $(BUILT_PRODUCTS_DIR)/DrawThingsStudio.app/Contents/MacOS/DrawThingsStudio` and `BUNDLE_LOADER = $(TEST_HOST)`. The target depends on the app target. The scheme's Test action includes it and sets the env var `UI_TESTING=1`, which bypasses keychain prompts.

- [ ] **Step 1:** Add the target to the pbxproj. Mirror the existing `DrawThingsStudioUITests` target's structure, but use `productType = "com.apple.product-type.bundle.unit-test"`.
- [ ] **Step 2:** Write `SmokeTests.testHostAppLoads`, which asserts `AppSettings.shared` is non-nil-accessible (`XCTAssertNotNil(AppSettings.shared as AnyObject)`).
- [ ] **Step 3:** Run `…-only-testing:DrawThingsStudioTests/SmokeTests`. Expected: `** TEST SUCCEEDED **`.
- [ ] **Step 4:** Run the full UI test suite once (`-only-testing:DrawThingsStudioUITests/NavigationTests`) to confirm the UI target still builds.
- [ ] **Step 5:** Commit `test: add DrawThingsStudioTests unit test target`.

---

### Task 2: Data model additions

**Files:**
- Create: `DrawThingsStudio/ComicDataModels.swift`
- Modify: `DrawThingsStudio/StoryDataModels.swift`, `DrawThingsStudio/DrawThingsStudioApp.swift` (schema list and version 5, with a history comment line)
- Test: `DrawThingsStudioTests/ComicDataModelTests.swift`

**Interfaces:**
- Produces:
  ```swift
  enum BalloonKind: String, Codable, CaseIterable { case speech, thought, shout, caption }
  struct DialogueLine: Codable, Equatable, Hashable {
      var speakerCharacterId: UUID?; var speakerName: String; var text: String; var kind: BalloonKind
  }
  // StoryScene
  var dialogueLinesJSON: String? = nil
  var dialogueLines: [DialogueLine] { get set }   // decodes/encodes dialogueLinesJSON; setter also rewrites dialogueText as "Name: text" lines
  // StoryProject
  var comicReadingRTL: Bool = false
  var comicPageSize: String = "usComic"           // "usComic" | "a4"
  var comicDPI: Int = 300
  // StoryChapter
  @Relationship(deleteRule: .cascade, inverse: \ComicPage.chapter) var pages: [ComicPage] = []
  var sortedPages: [ComicPage]
  @Model class ComicPage { id: UUID; sortOrder: Int; templateId: String; chapter: StoryChapter?
      @Relationship(deleteRule: .cascade, inverse: \ComicPanelPlacement.page) var placements: [ComicPanelPlacement] = [] }
  @Model class ComicPanelPlacement { id: UUID; slotIndex: Int; sceneId: UUID
      cropZoom: Double = 1.0; cropOffsetX: Double = 0; cropOffsetY: Double = 0   // offsets normalized -1…1
      page: ComicPage?
      @Relationship(deleteRule: .cascade, inverse: \ComicBalloon.placement) var balloons: [ComicBalloon] = [] }
  @Model class ComicBalloon { id: UUID; kindRaw: String; text: String; speakerName: String?
      x: Double; y: Double; width: Double; height: Double        // normalized 0…1 within panel, origin top-left
      tailX: Double; tailY: Double                               // normalized; ignored for caption
      userEdited: Bool = false; sortOrder: Int; placement: ComicPanelPlacement?
      var kind: BalloonKind { get set } }
  ```

- [ ] **Step 1:** Write the tests. All use an in-memory `ModelContainer` with the full schema.
  - `testDialogueLinesRoundTrip`: set two lines, then read them back equal. `dialogueText == "Mia: Hi\nTom: Hey"`.
  - `testDialogueLinesEmptyWhenNil`: `[]`.
  - `testChapterDeleteCascadesToPagesPlacementsBalloons`: after deleting the chapter, the fetch counts for all three new models are 0.
  - `testProjectComicDefaults`: `comicPageSize == "usComic"`, `comicDPI == 300`, `comicReadingRTL == false`.
- [ ] **Step 2:** Run them. Expected: they fail to compile (the types are missing).
- [ ] **Step 3:** Implement the models, register the three new classes in `Schema([...])`, and set `currentSchemaVersion = 5` with the comment `v5: comic models + scene dialogue lines (additive)`.
- [ ] **Step 4:** Run `…/ComicDataModelTests`. Expected: PASS. Build and launch the app against an existing store. Expected: the existing Story Studio projects are still present.
- [ ] **Step 5:** Commit `feat(comic): data models for pages, placements, balloons, dialogue lines`.

---

### Task 3: Backup coverage

**Files:**
- Modify: `DrawThingsStudio/SwiftDataBackupManager.swift`
- Test: `DrawThingsStudioTests/ComicBackupTests.swift`

**Interfaces:**
- Consumes: the Task 2 models.
- Produces: `StorySceneBackup.dialogueLinesJSON: String?`; `StoryProjectBackup.comicReadingRTL/comicPageSize/comicDPI` (all optional in the Codable struct, so old backups still decode); `StoryChapterBackup.pages: [ComicPageBackup]?`; and `ComicPageBackup`, `ComicPanelPlacementBackup`, `ComicBalloonBackup`, each with `init(from:)` and `toModel()`, following the existing pattern. On restore, pages are inserted after the chapter's scenes.

- [ ] **Step 1:** Write the tests.
  - `testComicDataSurvivesBackupRoundTrip`: build a project with one chapter, one scene, one page, one placement, and one balloon (`userEdited = true`, text `"A & B"`). Encode `StoryProjectBackup` to JSON, decode it, and `insert(into:)` a fresh in-memory context. All fields must be equal, including `sceneId` and `userEdited`.
  - `testOldBackupWithoutComicFieldsDecodes`: a JSON fixture with no `pages` and no comic keys decodes, and the defaults apply.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run them. Expected: PASS.
- [ ] **Step 5:** Commit `feat(comic): include comic data in Story Studio backups`.

---

### Task 4: Story importer core

**Files:**
- Create: `DrawThingsStudio/StoryImporter.swift`
- Test: `DrawThingsStudioTests/StoryImporterTests.swift` (includes `FakeLLMProvider: LLMProvider`, which returns scripted responses in order and records the prompts)

**Interfaces:**
- Consumes: `LLMProvider.generateText(prompt:)`, the Task 2 `DialogueLine`/`BalloonKind`, and the `StoryProject`/`StoryCharacter`/`StorySetting`/`StoryChapter`/`StoryScene`/`SceneCharacterPresence` initializers.
- Produces:
  ```swift
  struct ImportDraft: Codable, Equatable {
      var characters: [DraftCharacter]; var settings: [DraftSetting]; var chapters: [DraftChapter] }
  struct DraftCharacter: Codable, Equatable, Identifiable { var id = UUID(); var name, promptFragment: String; var physicalDescription, clothingDefault: String? }
  struct DraftSetting:  Codable, Equatable, Identifiable { var id = UUID(); var name, promptFragment: String; var timeOfDay, lighting: String? }
  struct DraftChapter:  Codable, Equatable, Identifiable { var id = UUID(); var title: String; var sourceText: String; var panels: [DraftPanel] }
  struct DraftPanel:    Codable, Equatable, Identifiable { var id = UUID(); var action: String; var dialogue: [DraftDialogue]; var narration: String?
      var characters: [String]; var setting: String?; var cameraAngle, mood: String?; var size: String }   // size ∈ full/half/quarter/wide, else "half"
  struct DraftDialogue: Codable, Equatable { var speaker: String; var text: String; var kind: String }       // kind ∈ speech/thought/shout, else speech
  enum StoryImportError: LocalizedError { case invalidJSON(String), emptyStory }

  enum StoryChunker { static func chunks(_ text: String, maxChars: Int = 6000) -> [(title: String?, text: String)] }
  enum LLMJSON { static func extractObject(_ raw: String) -> String? ; static func decode<T: Decodable>(_ t: T.Type, from raw: String) throws -> T }
  struct StoryImporter {
      let llm: any LLMProvider
      func castPass(story: String, lorebook: String?) async throws -> (characters: [DraftCharacter], settings: [DraftSetting])
      func breakdown(chapterTitle: String?, text: String, characters: [DraftCharacter], settings: [DraftSetting], artStyle: String) async throws -> DraftChapter
      func importStory(_ story: String, lorebook: String?, artStyle: String, onProgress: @MainActor (Int, Int) -> Void) async throws -> ImportDraft
  }
  extension ImportDraft {
      @MainActor func makeProject(name: String, artStyle: String, defaults: StoryProject?, in context: ModelContext) -> StoryProject
  }
  ```
- The cast pass sends the lorebook plus the first 12,000 characters of the story. The prompts require "JSON only". Character `promptFragment` must be **visual only** (appearance, hair, clothing, no personality), so the prompt says so explicitly.
- `decode` behaviour: extract the outermost `{…}` (stripping ``` fences), remove trailing commas before `}`/`]`, then decode. Each LLM call retries **once** on a decode failure, appending `"Your previous reply was not valid JSON: <error>. Reply with JSON only."`.
- `makeProject`:
  - sets `artStyle`;
  - sets `baseNegativePrompt` to the comic default (appended to `defaults?.baseNegativePrompt` if one is given);
  - copies the model/sampler/steps/guidance/shift/size from `defaults`;
  - maps speakers to characters case-insensitively, then by the first word of the name;
  - sets `scene.panelSizeHint`, `scene.dialogueLines`, `narratorText`, `actionDescription`, `settingId`, and the presences;
  - names scenes `"Panel N"` within each chapter.

- [ ] **Step 1:** Write the tests.
  - `testChunksOnChapterHeadings`: a text with `# Chapter 1` / `Chapter 2:` lines → 2 chunks with those titles.
  - `testChunksLongStoryOnParagraphs`: 20 paragraphs of 1,000 characters, no headings, maxChars 6000 → every chunk is ≤ 6000 characters, no paragraph is split, and joining the chunks gives back the original paragraphs in order.
  - `testParsesFencedJSON`: ```` ```json\n{"a":1,}\n``` ```` decodes.
  - `testRetriesOnceThenThrows`: a fake returns garbage twice → `StoryImportError.invalidJSON`, and the fake recorded exactly 2 calls, with the second prompt containing "not valid JSON".
  - `testImportStoryKeepsPanelOrderAcrossChunks`: a scripted cast, then 2 chapters → the draft has 2 chapters in input order, with their panels in order.
  - `testSpeakerMatchingIsLenient`: the cast has "Mia Chen"; dialogue speakers are "mia", "Mia", and "Stranger" → the first two get Mia's ID, the third gets a nil ID with `speakerName == "Stranger"`.
  - `testMakeProjectBuildsScenes`: counts match the draft, `panelSizeHint == "wide"` carries through, an unknown size becomes `"half"`, and the negative prompt contains `speech bubble`.
  - `testEmptyStoryThrows`.
- [ ] **Step 2:** Run them. Expected: FAIL (the types are missing).
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run `…/StoryImporterTests`. Expected: PASS.
- [ ] **Step 5:** Commit `feat(comic): story importer (chunking, LLM JSON, draft→project)`.

---

### Task 5: Import UI

**Files:**
- Create: `DrawThingsStudio/StoryImportView.swift` (`StoryImportViewModel` lives in the same file and is small)
- Modify: `DrawThingsStudio/StoryStudioView.swift` (adds a "New Comic from Story…" button beside the new-project control and in the project picker), `DrawThingsStudio/StoryProjectLibraryView.swift` (the same action)
- Test: `DrawThingsStudioUITests/StoryImportTests.swift` (the `SharedApp` pattern from `UITestsAppHelper.swift`)

**Interfaces:**
- Consumes: Task 4's `StoryImporter`, `ImportDraft.makeProject`, `ConfigPresetsManager`/`ModelConfig` presets for the defaults picker, and `StoryStudioViewModel.selectProject(_:)`.
- Produces:
  - `@MainActor final class StoryImportViewModel: ObservableObject`, with `storyText`, `lorebookText`, `projectName`, `artStyle`, `phase: Phase` (`.input`, `.running(done: Int, total: Int)`, `.review(ImportDraft)`, `.failed(String)`), `run()`, `rerunChapter(id: UUID)`, `mergeCharacter(_ from: UUID, into: UUID)` (which rewrites panel `characters` and dialogue `speaker`), `cancel()`, and `create(in: ModelContext) -> StoryProject`.
  - `struct StoryImportSheet: View`.
- Art-style presets: "Manga, black and white ink, screentone", "Western comic, bold inks, flat colors", "Graphic novel, painted", "Webtoon, clean lineart, soft colors", plus free text.
- Review screen:
  - editable lists of characters (name and fragment), settings, and chapters, each chapter with its panel count and an expandable list of panels showing action and dialogue;
  - delete-panel and re-run-chapter buttons;
  - "Create Project".
- Accessibility identifiers: `storyImport.storyText`, `storyImport.lorebookText`, `storyImport.run`, `storyImport.create`, `storyStudio.newComicFromStory`.

- [ ] **Step 1:** Write the UI tests.
  - `testNewComicFromStoryOpensSheet`: navigate to Story Studio, tap `storyStudio.newComicFromStory`, and assert that `storyImport.storyText` exists.
  - `testRunDisabledWhenStoryEmpty`: `storyImport.run` is disabled.
- [ ] **Step 2:** Run `-only-testing:DrawThingsStudioUITests/StoryImportTests`. Expected: FAIL.
- [ ] **Step 3:** Implement the sheet, view model and entry points. `run()` builds `StoryImporter(llm: AppSettings.shared.createLLMClient())` inside a cancellable `Task`.
- [ ] **Step 4:** Run the UI tests. Expected: PASS. Then do a manual check with Ollama running: paste a story of about 3 short chapters and confirm the review screen shows the characters and panels, and that Create opens the project in Story Studio.
- [ ] **Step 5:** Commit `feat(comic): import story sheet with review step`.

---

### Task 6: Panel sizing and batch generation

**Files:**
- Create: `DrawThingsStudio/PanelSizing.swift`
- Modify: `DrawThingsStudio/StoryStudioViewModel.swift`, `DrawThingsStudio/PromptAssembler.swift` (`toGenerationConfig` uses `PanelSizing` when the scene has no width/height override), `DrawThingsStudio/StoryStudioView.swift` (adds "Generate chapter" and "Generate all ungenerated" buttons in the navigator chapter context menu and the preview column, plus a batch progress line "Panel 3 of 12" and Cancel)
- Test: `DrawThingsStudioTests/PanelSizingTests.swift`

**Interfaces:**
- Produces:
  ```swift
  enum PanelSizing {
      static func aspect(forHint hint: String?, pageAspect: Double) -> Double        // width/height
      static func dimensions(forHint hint: String?, project: StoryProject) -> (width: Int, height: Int)
      static func pageAspect(for project: StoryProject) -> Double                    // from comicPageSize
  }
  // StoryStudioViewModel
  @Published var batchProgress: (done: Int, total: Int)?
  func generate(scene: StoryScene, project: StoryProject, promptOverride: String?) async throws   // extracted body of generateScene()
  func generateChapter(_ chapter: StoryChapter)          // sequential, scenes with no variants
  func generateAllUngenerated()                           // across sortedChapters
  ```
- `generateScene()` keeps its current behaviour by calling `generate(scene:project:promptOverride: editablePrompt.isEmpty ? nil : editablePrompt)`. Batch runs pass `nil`, so each scene uses its own assembled prompt. `cancelGeneration()` also cancels a batch and clears `batchProgress`.

- [ ] **Step 1:** Write the tests. For a project at 1024×1024 with `usComic`:
  - `testWideHintIs2_5to1`: `dimensions("wide")` gives width 1024 and a height that is a multiple of 64 and closest to 409.6, i.e. 384 or 448; assert 384 ≤ h ≤ 448.
  - `testQuarterIsSquare`: 1024×1024.
  - `testHalfIs4to3`: 1024×768.
  - `testFullUsesPageAspect`: height 1024, width a multiple of 64 within ±64 of 1024×(6.625/10.25).
  - `testNilHintIsFull`.
  - `testSceneOverrideWins`: `toGenerationConfig` with `widthOverride = 512` gives width 512.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement. Round each side to the nearest multiple of 64, minimum 256.
- [ ] **Step 4:** Run `…/PanelSizingTests`. Expected: PASS. Build the app. Manual check: generate a chapter of 3 panels against Draw Things and confirm 3 variants appear in order, and that Cancel stops after the current panel.
- [ ] **Step 5:** Commit `feat(comic): panel-size-aware generation and chapter batch generate`.

---

### Task 7: Layout templates and auto-layout

**Files:**
- Create: `DrawThingsStudio/ComicLayoutTemplates.swift`, `DrawThingsStudio/ComicAutoLayout.swift`
- Test: `DrawThingsStudioTests/ComicAutoLayoutTests.swift`

**Interfaces:**
- Consumes: `DialogueLine`, `BalloonKind`.
- Produces:
  ```swift
  struct ComicTemplate: Identifiable { let id: String; let name: String; let slots: [CGRect] }   // normalized 0…1 in the page's live area, top-left origin, reading order LTR
  enum ComicTemplates {
      static let all: [ComicTemplate]       // ids: "splash","stack2","rows3","grid2x2","grid2x3","bigTop2","wide1grid2x2"
      static func template(id: String) -> ComicTemplate          // falls back to "grid2x2"
      static func slots(for t: ComicTemplate, rtl: Bool) -> [CGRect]   // mirrors x when rtl; slot order stays reading order
      static let gutter: CGFloat = 0.015; static let margin: CGFloat = 0.05   // fractions of page width
  }
  struct LayoutInputPanel { let sceneId: UUID; let hint: String?; let imageAspect: Double }
  struct PlannedPage: Equatable { let templateId: String; let sceneIds: [UUID] }
  struct PlannedBalloon: Equatable { let kind: BalloonKind; let text: String; let speakerName: String?; let frame: CGRect; let tail: CGPoint }
  enum ComicAutoLayout {
      static func planPages(_ panels: [LayoutInputPanel], pageAspect: Double) -> [PlannedPage]
      static func planBalloons(narration: String?, dialogue: [DialogueLine], rtl: Bool) -> [PlannedBalloon]
      static func cropLoss(imageAspect: Double, slotAspect: Double) -> Double   // fraction of image area cut by aspect-fill
  }
  ```
- `planPages` algorithm:
  - A greedy walk in order.
  - A `full` panel → a `splash` page on its own.
  - Otherwise, take the next run of up to 6 non-full panels and, for k = min(run, 6) down to 1, consider every template with exactly k slots. Score = mean `cropLoss` of each panel against its slot's aspect (using the page aspect).
  - Pick the lowest score. Prefer a larger k when scores are within 0.05, and prefer templates whose cropLoss is ≤ 0.25 for every panel.
  - Emit the page and continue.
  - 1-slot fallback: `splash`.
- `planBalloons`:
  - Narration becomes a caption at (0.03, 0.03), width 0.5. In RTL it is mirrored to the top-right.
  - Dialogue lines are stacked down from y = 0.03, alternating x between 0.05 and 0.45 (mirrored in RTL), width 0.5. The initial height is estimated as 0.08 per 40 characters (the renderer refines it).
  - The tail sits at (frame.midX, min(frame.maxY + 0.12, 0.95)).

- [ ] **Step 1:** Write the tests.
  - `testEveryTemplateSlotsInsideUnitRectAndNonOverlapping`.
  - `testRTLMirrorsSlots`: for `grid2x2`, slot 0's x under rtl equals 1 − slot.maxX of LTR slot 0.
  - `testFullPanelGetsSplashPage`: [half, full, half] → 3 pages, the middle one `splash` with 1 scene.
  - `testAllScenesPlacedExactlyOnceInOrder`: 11 mixed panels; the concatenation of `sceneIds` equals the input order.
  - `testWidePanelsPreferRowTemplates`: 3 wide panels at aspect 2.5 → template `rows3`.
  - `testCropLossZeroForMatchingAspect`, `testCropLossHalfFor2to1In1to1`: 0.5.
  - `testNarrationBecomesCaptionTopLeft`, and `testDialogueStacksInReadingOrder`: each balloon's y is ≥ the previous one's.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement the templates (normalized rects, gutters applied inside the definitions) and the auto-layout.
- [ ] **Step 4:** Run `…/ComicAutoLayoutTests`. Expected: PASS.
- [ ] **Step 5:** Commit `feat(comic): page templates and auto-layout planner`.

---

### Task 8: Page renderer

**Files:**
- Create: `DrawThingsStudio/ComicPageRenderer.swift`
- Test: `DrawThingsStudioTests/ComicPageRendererTests.swift`

**Interfaces:**
- Consumes: `ComicTemplates`, `BalloonKind`.
- Produces:
  ```swift
  struct RenderablePanel { let slot: CGRect; let image: CGImage?; let cropZoom: Double; let cropOffset: CGPoint; let balloons: [RenderableBalloon] }
  struct RenderableBalloon { let kind: BalloonKind; let text: String; let frame: CGRect; let tail: CGPoint }  // normalized within panel
  struct RenderablePage { let pageSize: CGSize /* points */; let panels: [RenderablePanel] }
  enum ComicPageRenderer {
      static func draw(_ page: RenderablePage, in ctx: CGContext)          // ctx in points, origin bottom-left (CG); renderer flips internally
      static func renderImage(_ page: RenderablePage, scale: CGFloat) -> CGImage
      static func fittedFontSize(text: String, in size: CGSize, max: CGFloat = 14, min: CGFloat = 7) -> CGFloat
      static func balloonFrameFitting(_ b: RenderableBalloon, panelSize: CGSize) -> CGRect   // grows height up to 0.6 of panel when min font overflows
      static func pageSize(for project: StoryProject) -> CGSize           // inches × 72
  }
  ```
- Drawing:
  - White page; each slot gets a black 1.5pt border, with the image drawn aspect-fill and the zoom/offset applied inside a clip.
  - A nil image draws a grey (0.85) fill with the label "Missing image".
  - Balloon shapes:
    - speech = ellipse with a triangular tail;
    - thought = ellipse with a scalloped edge (8–12 arcs), and its tail as 2–3 shrinking circles;
    - shout = a jagged polygon (16 points, alternating radius 1.0/0.85);
    - caption = a rectangle with a pale-yellow fill (1.0, 0.97, 0.8).
  - White fill and a 1.2pt black stroke. Text is centred and uppercased, in the CoreText system font, bold for shout. The font is `"Comic Sans MS"` when available, else the system font. This is a builder's choice, left to change.

- [ ] **Step 1:** Write the tests.
  - `testRendersNonBlankPage`: a page with one red 100×100 image panel; the rendered pixel at the slot centre is red-dominant, and a pixel in the margin is white.
  - `testMissingImageRendersPlaceholder`: the pixel at the slot centre is ≈ grey 0.85.
  - `testLongTextShrinksThenGrowsBalloon`: `fittedFontSize` of 400 characters in 100×40 returns 7; `balloonFrameFitting` returns a height greater than the input height and ≤ 0.6 × panel height.
  - `testShortTextKeepsMaxFont`: returns 14.
  - `testUSComicPageSize`: 477×738 points.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run `…/ComicPageRendererTests`. Expected: PASS.
- [ ] **Step 5:** Commit `feat(comic): CoreGraphics page renderer with balloons`.

---

### Task 9: ZIP writer and exporters

**Files:**
- Create: `DrawThingsStudio/ZipWriter.swift`, `DrawThingsStudio/ComicExporter.swift`
- Test: `DrawThingsStudioTests/ComicExporterTests.swift`

**Interfaces:**
- Consumes: `ComicPageRenderer`, `RenderablePage`.
- Produces:
  ```swift
  struct ZipWriter {
      mutating func addFile(name: String, data: Data)        // method 0 (stored), CRC-32 (IEEE, table-based), DOS time from Date()
      func finalize() -> Data                                // local headers + central directory + EOCD; no ZIP64 (fail precondition if > 4 GB)
      static func crc32(_ data: Data) -> UInt32
  }
  struct ComicExportMetadata { let title: String; let series: String; let number: Int?; let rtl: Bool; let pageCount: Int }
  enum ComicExporter {
      static func pdfData(pages: [RenderablePage], title: String) -> Data
      static func cbzData(pages: [RenderablePage], metadata: ComicExportMetadata, dpi: Int) -> Data
      static func comicInfoXML(_ m: ComicExportMetadata) -> String
      static func pageFileName(_ index: Int) -> String     // 0-based index → "0001.jpg"
  }
  ```
- The PDF sets `kCGPDFContextTitle`, with one page per `RenderablePage` at `pageSize` points (vector balloons and text, raster images).
- CBZ: each page goes through `renderImage(scale: dpi/72)` → JPEG at 0.9 via `NSBitmapImageRep`. `ComicInfo.xml` is the first entry. `ComicInfo.xml` has Title, Series, Number (if present), PageCount, and `Manga` = `YesAndRightToLeft` or `No`, all XML-escaped.

- [ ] **Step 1:** Write the tests.
  - `testCRC32KnownVector`: `crc32("123456789") == 0xCBF43926`.
  - `testZipStructure`: two files → the data starts with `PK\u{3}\u{4}`, contains exactly one EOCD signature `PK\u{5}\u{6}` whose entry count is 2, and the central-directory names are in insertion order.
  - `testZipRoundTripViaFoundation`: write the ZIP to the test's temporary directory and read the first entry's bytes back by parsing its local header, matching the input. (`unzip -t` can't run inside the sandboxed host, so it's checked manually in Task 10.)
  - `testComicInfoEscapesXML`: title `Tom & Jerry <1>` → contains `Tom &amp; Jerry &lt;1&gt;`; `rtl` → contains `YesAndRightToLeft`.
  - `testCBZHasComicInfoAndOrderedPages`: 3 pages → entry names `["ComicInfo.xml","0001.jpg","0002.jpg","0003.jpg"]`.
  - `testPDFPageCount`: `CGPDFDocument(data)` has 2 pages for 2 inputs, and the media box equals the page size.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run `…/ComicExporterTests`. Expected: PASS.
- [ ] **Step 5:** Commit `feat(comic): stored ZIP writer, PDF and CBZ exporters`.

---

### Task 10: Comic tab (layout editing and export UI)

**Files:**
- Create: `DrawThingsStudio/ComicLayoutViewModel.swift`, `DrawThingsStudio/ComicLayoutView.swift`
- Modify:
  - `DrawThingsStudio/StoryStudioView.swift`: a segmented "Scenes | Comic" switch in the project header. In Comic mode, the centre and right columns are replaced by `ComicLayoutView`, and the navigator stays.
  - `DrawThingsStudio/StoryStudioViewModel.swift`: after `dialogueLines`/`narratorText` edits, and on approve/unapprove, notify `ComicLayoutViewModel.sceneDidChange(_:)`.
  - `DrawThingsStudio/SceneEditorView.swift`: a structured dialogue editor (a list of speaker picker + text + kind) bound to `scene.dialogueLines`, replacing the free-text field. A legacy `dialogueText` with no JSON is shown read-only with a "Convert" button that splits it on `Name: text` lines.
  - `DrawThingsStudio/ProjectSettingsSheet` (in `StoryStudioView.swift`): page size, DPI, and reading direction.
- Test: `DrawThingsStudioTests/ComicLayoutViewModelTests.swift`, `DrawThingsStudioUITests/ComicLayoutTests.swift`

**Interfaces:**
- Consumes: Tasks 2, 7, 8 and 9. `StoryStudioViewModel.imageForVariant(_:)` (via `scene.approvedVariant`).
- Produces:
  ```swift
  @MainActor final class ComicLayoutViewModel: ObservableObject {
      init(context: ModelContext)
      @Published var chapter: StoryChapter?; @Published var selectedPage: ComicPage?; @Published var selectedBalloon: ComicBalloon?
      var unplacedApprovedScenes: [StoryScene] { get }           // the tray
      func autoLayoutChapter()                                   // creates pages only for approved scenes not yet placed; never deletes user pages
      func relayoutPage(_ page: ComicPage)                       // re-plans balloons; keeps userEdited ones
      func setTemplate(_ templateId: String, for page: ComicPage) // extra placements move to the tray (deleted), missing slots stay empty
      func place(sceneId: UUID, on page: ComicPage, slot: Int)   // swaps if occupied
      func updateBalloon(_ b: ComicBalloon, frame: CGRect?, tail: CGPoint?, text: String?)   // sets userEdited = true
      func sceneDidChange(_ scene: StoryScene)                   // rebuilds that scene's non-userEdited balloons; removes placement if scene unapproved
      func renderable(_ page: ComicPage) -> RenderablePage
      func export(format: ExportFormat, scope: ExportScope) async throws   // NSSavePanel; writes Data
  }
  enum ExportFormat { case pdf, cbz }; enum ExportScope { case chapter, project }
  ```
- Export remembers the last export folder as a security-scoped bookmark in UserDefaults (key `dts.comicExportFolderBookmark`, following the DT Project Browser's bookmark pattern) and passes it to `NSSavePanel.directoryURL`. The default filename is `<project name> - <chapter title>.pdf|cbz`, or `<project name>.pdf|cbz` for project scope. Project-scope CBZ pages run through the chapters in order.
- View:
  - Left: page thumbnails (via `renderImage` at a small scale) with add, delete and reorder controls.
  - Centre: the selected page drawn by the same renderer in a SwiftUI `Canvas`, with overlay hit targets for slots (drag a scene from the tray or another slot; pinch or scroll to zoom; drag to pan the crop) and for balloons (drag to move, corner handle to resize, tail handle, double-click to edit text, a kind picker in the inspector).
  - Right: the template picker, the "Not yet approved / unplaced" tray, an "Auto-layout chapter" button, and Export PDF / Export CBZ with a scope picker.
- Accessibility identifiers: `storyStudio.modeComic`, `comic.autoLayout`, `comic.exportPDF`, `comic.exportCBZ`, `comic.templatePicker`.

- [ ] **Step 1:** Write the unit tests (in-memory context; the scenes have approved variants with nil image paths).
  - `testAutoLayoutPlacesOnlyApproved`: 4 scenes, 3 approved → 3 placements in total, and the tray holds 0 approved-unplaced scenes.
  - `testAutoLayoutIsIdempotent`: running it twice gives the same page count.
  - `testRelayoutKeepsUserEditedBalloons`: edit a balloon's text to "X" → relayout → the "X" balloon is still present, and the other balloons are regenerated.
  - `testSceneDialogueChangeUpdatesOnlyUneditedBalloons`.
  - `testUnapproveRemovesPlacement`.
  - `testSetTemplateWithFewerSlotsReturnsScenesToTray`.
  - `testRTLProjectMirrorsRenderableSlots`.
- [ ] **Step 2:** Write the UI tests. `testComicModeShowsControls`: switch to `storyStudio.modeComic` and assert that `comic.autoLayout`, `comic.exportPDF` and `comic.exportCBZ` exist.
- [ ] **Step 3:** Run them. Expected: FAIL.
- [ ] **Step 4:** Implement the view model, then the view, then the scene-editor dialogue editor and the project settings fields.
- [ ] **Step 5:** Run `…/ComicLayoutViewModelTests` and `-only-testing:DrawThingsStudioUITests/ComicLayoutTests`. Expected: PASS.
- [ ] **Step 6:** Manual end-to-end:
  1. import a short story;
  2. generate and approve at least 5 panels;
  3. switch to Comic and run Auto-layout;
  4. move a balloon and edit its text;
  5. export the CBZ to `~/Downloads/test.cbz`, then run `unzip -t ~/Downloads/test.cbz` (expected: `No errors detected`) and open it in a comic reader;
  6. export the PDF and open it in Preview.

  Pages, balloons and lettering must match the on-screen preview.
- [ ] **Step 7:** Update `CLAUDE.md` (Key Files table, a Story Studio "Comic workflow" section, and mark roadmap Phase 2 batch generation and Phase 5 PDF/CBZ as done) and `README.md` (a features bullet).
- [ ] **Step 8:** Commit `feat(comic): comic layout tab with balloon editing and PDF/CBZ export`.
