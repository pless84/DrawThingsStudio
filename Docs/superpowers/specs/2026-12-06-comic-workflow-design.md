# Comic Workflow: SpicyWriter Story → Draw Things → PDF / CBZ

Date: 2026-12-06
Status: Draft, awaiting approval

## Intent

The user writes stories on [SpicyWriter](https://spicywriter.com/) and wants to turn **many** of them into finished comics. The comics are drawn with Draw Things, orchestrated by DrawThingsStudio, and delivered as **PDF or CBZ** files.

Because this repeats for every story, the goal is a short, repeatable loop inside the app:

> paste story → review the generated project → generate & approve panels → lay out pages → export

## Goals

1. **Story import:** paste SpicyWriter story text (plus an optional lorebook) and get a populated Story Studio project with characters, settings, chapters, and scenes, where each scene is one panel with action, dialogue, and narration.
2. **Panel generation:** reuse the existing Story Studio generation, variant, and approval flow against Draw Things, unchanged except where noted.
3. **Comic page layout:** a new view that places approved panels into page templates and draws speech bubbles and caption boxes as overlays the user can edit.
4. **Export:** the whole comic, or a single chapter, as PDF or CBZ.

## Non-goals

- Fetching stories from SpicyWriter automatically. The site has no public API or documented export, and stories sit behind a login. Input is copy-paste or a `.txt`/`.md` file.
- Having the image model draw text or bubbles.
- A free-form page editor with arbitrary panel shapes, rotation, or gutters drawn by hand. Templates only, for v1.
- Cloud LLMs. Import uses the user's already-configured local provider (Ollama / LM Studio / Jan).
- Web/comic-reader publishing, or EPUB.

## Anti-goals (failure even if it "works")

- **Characters drift between panels.** Import must produce strong, reusable character prompt fragments. Losing these defeats the purpose.
- **Lettering is garbled or uneditable.** All text is rendered by the app from the scene fields and is always editable.
- **Import is all-or-nothing.** If the LLM output is bad, the user must be able to review and fix it before it becomes a project, and to re-run one chapter without redoing everything.
- **Per-story busywork.** If each new story needs lots of manual setup, the feature has failed its "multiple stories" purpose.

## Constraints

- macOS 14+, SwiftUI + SwiftData + MVVM, `@MainActor` view models, neumorphic design system (`NeumorphicStyle.swift`).
- App is **sandboxed**. Exports go through `NSSavePanel`. No shelling out to `zip`.
- No new third-party dependencies unless clearly justified. PDF uses PDFKit/CoreGraphics. CBZ uses a small in-app ZIP writer (store/no compression is acceptable; JPEG pages don't compress further).
- Local LLMs have limited context windows. Long stories must be processed in chunks.
- The content may be adult fiction. The app is a local tool; it must not add content filtering of its own, and nothing is sent anywhere but the user's local LLM and Draw Things.

## Approaches considered

| | Approach | Trade-off | Decision |
|-|-|-|-|
| **A** | Everything in DrawThingsStudio: LLM import → Story Studio → in-app page layout with app-rendered lettering → PDF/CBZ export | Most work; covers roadmap Phase 2 (chapters) + Phase 5 (comic export) | **Chosen.** Builds on existing Story Studio; editable lettering; one-tool loop for repeated use |
| B | Image model draws bubbles/text | Little to build, but text is unreliable and uneditable | Rejected |
| C | App exports panels + script JSON; external Python tool composes pages | Fast first version, but two tools, no preview, no in-app tweaking | Rejected |

## What exists today (relevant)

- `StoryDataModels.swift`: `StoryProject` → `StoryChapter` → `StoryScene`, plus `StoryCharacter` (with `promptFragment`, `physicalDescription`, `clothingDefault`), `StorySetting`, `SceneCharacterPresence`, `SceneVariant` (with `isApproved`/`isSelected`). `StoryScene` already has `actionDescription`, `dialogueText`, `narratorText`, `cameraAngle`, `mood`, and `panelSizeHint`.
- `PromptAssembler.swift` composes prompts from art style + setting + characters + action + camera/mood.
- `StoryStudioViewModel.generateScene()` generates a single scene via `DrawThingsProvider`.
- `LLMProvider` protocol (`generateText`) plus `AppSettings.shared.createLLMClient()`.

## Design

### 1. Story Import

**Entry point:** a "New Comic from Story…" action in Story Studio and the Story Projects library.

**Input sheet:**
- Story text: a large text area, or "Open file…" for `.txt`/`.md`.
- Lorebook (optional): a second text area. SpicyWriter lorebooks typically hold recurring characters and world details. They are the preferred source for character and setting descriptions.
- Project name, art style (free text plus presets such as "manga, black and white inks" or "western comic, colored"), and target panels per page. Generation defaults come from a chosen config preset or the existing project defaults.

**Processing (LLM, chunked):**
1. **Cast pass:** lorebook + the first portion of the story → a list of characters (name, visual-only prompt fragment, physical description, default clothing) and settings (name, visual prompt fragment, time of day, lighting).
2. **Breakdown pass:** for each story chunk (split on chapter headings if present, else roughly fixed-size chunks on paragraph boundaries) → chapters → panels. Each panel carries action, dialogue lines (speaker + text), narration, which characters are present, setting, camera angle, mood, and a size hint using the **existing** `panelSizeHint` values (`full`/`half`/`quarter`/`wide`, as in `SceneEditorView`'s picker); no new value set, no migration. The known cast is included so names match.
3. The LLM must return **JSON**. Responses are parsed leniently: strip code fences, retry once with an error message on parse failure, then surface the error.

**Review step (before anything is saved):** a preview listing characters, settings, and chapters with panel counts. The user can edit names and fragments, merge duplicate characters, delete panels, and re-run a single chapter. "Create Project" writes the SwiftData objects.

*(Builder's call, v1.)* Re-running a chapter is available **only in the review step**. Once the project exists, fixes are made by hand in the scene editor. Merging a re-import into scenes that already have variants, approvals, and lettering is out of scope.

**Data change:** dialogue needs speakers, so the free-text `dialogueText` is not enough. Add a structured field to `StoryScene`, for example `dialogueLinesJSON: String?` holding `[{speakerCharacterId?, speakerName, text, kind: speech|thought|shout}]`. Keep `dialogueText` as the flattened fallback. The model change must be a lightweight SwiftData migration (new optional properties only).

### 2. Panel Generation

- Reuse `generateScene()`. Add **"Generate chapter"** / **"Generate all ungenerated"** batch actions that run scenes sequentially, with progress and cancel (this is roadmap Phase 2).
- **Order (user's decision): generate first, lay out after.** Panels are generated and approved in Story Studio before any page layout exists. The panel's aspect ratio comes from `panelSizeHint` (full → page aspect; wide → ~2.5:1; half → ~4:3; quarter → ~1:1), snapped to Draw Things-valid sizes (multiples of 64).
- Prompts must **not** ask for text or speech bubbles. Add "text, speech bubble, watermark, letters" to the default negative prompt for comic projects.

### 3. Comic Page Layout ("Comic" view)

**Model additions:**
- `ComicPage` (SwiftData), belonging to a `StoryChapter`: `sortOrder`, `templateId`.
- `ComicPanelPlacement`: `page`, `slotIndex`, `sceneId`, crop/offset within the slot (pan/zoom of the image).
- `ComicBalloon`: `placement`, `kind` (speech/thought/shout/caption), `text`, `speakerName`, normalized position and size within the panel, tail target point.

**Templates:** a built-in set defined in code as normalized rectangles, e.g. splash (1), 2-stack, 3-row, 2×2, 2×3, big-top + 2 bottom, 1 wide + 2×2. Fixed gutters and page margins.

**Auto-layout** runs on demand. It uses only **approved** scenes. Scenes without an approved image are skipped and listed in a "not yet approved" tray, from which they can be placed once approved.
- Images are fitted to their slot with **aspect-fill + crop**. The user adjusts the crop with pan/zoom.
- When the crop would cut off a lot of the image (aspect mismatch above roughly 25%), the template picker prefers templates whose slot shapes match the run of approved images. No regeneration from layout in v1.
- Walk the chapter's approved scenes in order and greedily choose templates that match the run of size hints (a `full` gets its own page, etc.).
- Auto-place balloons:
  - narration → caption box at the top-left of the panel;
  - dialogue lines → speech balloons stacked top-to-bottom, left-to-right, in reading order;
  - tails point toward the panel's lower-centre by default.

**Editing:**
- Change a page's template.
- Drag panels between slots.
- Pan/zoom an image within its slot.
- Drag or resize balloons and move tail targets.
- Edit balloon text. This edits the balloon only, not the scene.
- Re-run auto-layout on a page.

*(Builder's call.)* Each `ComicBalloon` has a `userEdited` flag, set when the user moves, resizes, or retypes it.
- Re-running auto-layout rebuilds only the balloons that aren't user-edited.
- Editing a scene's dialogue or narration updates that scene's balloons that aren't user-edited.
- User-edited balloons are never touched automatically.

**Rendering:** a single CoreGraphics page renderer used for both the on-screen preview and export, so what you see is what you export.

Balloons are drawn as:
- an ellipse or rounded rectangle with a tail (speech),
- a cloud (thought),
- a jagged outline (shout),
- a rectangle (caption).

Each uses an auto-fit comic-style font with a black stroke on a white fill.

**Reading direction:** left-to-right by default, with a per-project toggle for right-to-left (manga).

### 4. Export

- **Scope:** the whole project or the current chapter.
- **Page size:** a per-project setting, default US comic 6.625×10.25 in. A4 and "match panels" are also offered. Output DPI defaults to 300.
- **PDF:** vector balloons and text over raster panels via the CoreGraphics PDF context. The title is set from the project name.
- **CBZ:**
  - pages rendered to JPEG (quality ~90) at the chosen DPI and named `0001.jpg`…;
  - `ComicInfo.xml` (Title, Series = project name, Number = chapter, PageCount, Manga=YesAndRightToLeft when RTL);
  - zipped with an in-app ZIP writer.
- Exports are saved via `NSSavePanel`. The last export folder is remembered with a security-scoped bookmark.

### 4b. Backups

*(Answered by the existing project.)* `SwiftDataBackupManager` already backs up Story Studio to JSON so that schema changes can't wipe user work. Extend it:
- add the new `StoryScene`/`StoryProject` fields;
- add `ComicPage`, `ComicPanelPlacement`, and `ComicBalloon` backup structs;
- restore them after scenes, since they reference scene IDs.

### 5. Where things live (suggested)

- `StoryImporter.swift`: chunking, LLM prompts, JSON parsing, review model.
- `StoryImportView.swift`: input and review sheets.
- `ComicDataModels.swift`: `ComicPage`, `ComicPanelPlacement`, `ComicBalloon`, plus registration in `DrawThingsStudioApp.swift`.
- `ComicLayoutTemplates.swift`, `ComicPageRenderer.swift`, `ComicLayoutView.swift`, `ComicLayoutViewModel.swift`.
- `ComicExporter.swift` (PDF + CBZ) and `ZipWriter.swift`.
- Navigation: a "Comic" tab or mode inside Story Studio (preferred), not a new sidebar item.

## Decided by the user

- Build it into the app (approach A), reusable across many stories.
- Output formats: PDF and CBZ.
- Source: SpicyWriter (spicywriter.com). Input by paste or file.
- Workflow order: generate and approve panels first; lay out pages afterwards (cropping to fit).

## Left to the builder

- Exact LLM prompt wording, chunk sizes, and the retry policy.
- The exact template set and gutter/margin values.
- Balloon shape drawing details and the font choice (bundled or system), as long as the result reads as comic lettering.
- Test strategy: unit tests for the importer JSON parsing, the ZIP writer (output opens with `unzip -t`), the template geometry, and the page renderer; UI tests following the existing `SharedApp` pattern for the import sheet and Comic view.
