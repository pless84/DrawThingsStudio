//
//  StoryImporter.swift
//  DrawThingsStudio
//
//  Turns pasted prose (plus an optional lorebook) into a comic draft via a local LLM:
//  chunking → cast pass (characters + settings) → per-chapter panel breakdown → Story Studio project.
//

import Foundation
import SwiftData

// MARK: - Draft types

struct ImportDraft: Codable, Equatable {
    var characters: [DraftCharacter]
    var settings: [DraftSetting]
    var chapters: [DraftChapter]
}

struct DraftCharacter: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var promptFragment: String
    var physicalDescription: String?
    var clothingDefault: String?
}

struct DraftSetting: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var promptFragment: String
    var timeOfDay: String?
    var lighting: String?
}

struct DraftChapter: Codable, Equatable, Identifiable {
    var id = UUID()
    var title: String
    /// The chunk of story text this chapter was generated from (enables re-running a chapter).
    var sourceText: String
    var panels: [DraftPanel]
}

struct DraftPanel: Codable, Equatable, Identifiable {
    var id = UUID()
    var action: String
    var dialogue: [DraftDialogue]
    var narration: String?
    var characters: [String]
    var setting: String?
    var cameraAngle: String?
    var mood: String?
    /// One of `DraftPanel.allowedSizes`; anything else is normalized to "half" at decode time.
    var size: String

    static let allowedSizes: Set<String> = ["full", "half", "quarter", "wide"]

    static func normalizedSize(_ raw: String?) -> String {
        let s = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allowedSizes.contains(s) ? s : "half"
    }
}

struct DraftDialogue: Codable, Equatable {
    var speaker: String
    var text: String
    /// One of speech/thought/shout; anything else is normalized to "speech" at decode time.
    var kind: String

    static let allowedKinds: Set<String> = ["speech", "thought", "shout"]

    static func normalizedKind(_ raw: String?) -> String {
        let k = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allowedKinds.contains(k) ? k : "speech"
    }
}

// MARK: Lenient decoding
// The LLM never sends `id`s and often omits optional/array fields. Missing ids get a fresh UUID,
// missing arrays become [], missing strings become "". Size/kind are normalized HERE (at decode),
// so every DraftPanel/DraftDialogue in memory already holds a valid value.

private extension KeyedDecodingContainer {
    func lenientString(_ key: Key) -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return String(i) }
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return String(d) }
        return nil
    }
}

extension ImportDraft {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        characters = (try? c.decodeIfPresent([DraftCharacter].self, forKey: .characters)) ?? []
        settings = (try? c.decodeIfPresent([DraftSetting].self, forKey: .settings)) ?? []
        chapters = (try? c.decodeIfPresent([DraftChapter].self, forKey: .chapters)) ?? []
    }
}

extension DraftCharacter {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = c.lenientString(.name) ?? ""
        promptFragment = c.lenientString(.promptFragment) ?? ""
        physicalDescription = c.lenientString(.physicalDescription)
        clothingDefault = c.lenientString(.clothingDefault)
    }
}

extension DraftSetting {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = c.lenientString(.name) ?? ""
        promptFragment = c.lenientString(.promptFragment) ?? ""
        timeOfDay = c.lenientString(.timeOfDay)
        lighting = c.lenientString(.lighting)
    }
}

extension DraftChapter {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        title = c.lenientString(.title) ?? ""
        sourceText = c.lenientString(.sourceText) ?? ""
        panels = try c.decodeIfPresent([DraftPanel].self, forKey: .panels) ?? []
    }
}

extension DraftPanel {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        action = c.lenientString(.action) ?? ""
        // Element-wise so one bad entry doesn't drop the rest. Dialogue entries may be objects or
        // "Speaker: text" strings; characters may be an array of strings or a single (comma-separated) string.
        if let items = try? c.decodeIfPresent([LossyDialogue].self, forKey: .dialogue) {
            dialogue = items.compactMap(\.value)
        } else if let single = try? c.decodeIfPresent(String.self, forKey: .dialogue) {
            dialogue = [DraftDialogue(parsing: single)].compactMap { $0 }
        } else {
            dialogue = []
        }
        narration = c.lenientString(.narration)
        if let items = try? c.decodeIfPresent([LossyString].self, forKey: .characters) {
            characters = items.compactMap(\.value)
        } else if let single = try? c.decodeIfPresent(String.self, forKey: .characters) {
            characters = single.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        } else {
            characters = []
        }
        setting = c.lenientString(.setting)
        cameraAngle = c.lenientString(.cameraAngle)
        mood = c.lenientString(.mood)
        size = DraftPanel.normalizedSize(c.lenientString(.size))
    }
}

extension DraftDialogue {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        speaker = c.lenientString(.speaker) ?? ""
        text = c.lenientString(.text) ?? ""
        kind = DraftDialogue.normalizedKind(c.lenientString(.kind))
    }

    /// Parses a plain-string dialogue entry: "Mia: hi" → speaker "Mia", text "hi";
    /// no colon → speaker "", text = whole string. Returns nil when there is no text.
    init?(parsing raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colon = s.firstIndex(of: ":") {
            speaker = s[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
            text = s[s.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            speaker = ""
            text = s
        }
        kind = "speech"
        if text.isEmpty { return nil }
    }
}

/// One element of a `dialogue` array: an object or a "Speaker: text" string. Invalid elements
/// (wrong type, or no text) decode to `value == nil` instead of failing the whole array.
private struct LossyDialogue: Decodable {
    let value: DraftDialogue?

    init(from decoder: Decoder) throws {
        if let s = try? decoder.singleValueContainer().decode(String.self) {
            value = DraftDialogue(parsing: s)
        } else if let d = try? DraftDialogue(from: decoder),
                  !d.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            value = d
        } else {
            value = nil
        }
    }
}

/// One element of a string array; non-string or blank elements decode to `value == nil`.
private struct LossyString: Decodable {
    let value: String?

    init(from decoder: Decoder) throws {
        let s = (try? decoder.singleValueContainer().decode(String.self))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        value = (s?.isEmpty ?? true) ? nil : s
    }
}

// MARK: - Errors

enum StoryImportError: LocalizedError {
    case invalidJSON(String)
    case emptyStory

    var errorDescription: String? {
        switch self {
        case .invalidJSON(let detail):
            return "The language model did not return valid JSON: \(detail)"
        case .emptyStory:
            return "The story is empty. Paste some story text to import."
        }
    }
}

// MARK: - Chunking

enum StoryChunker {
    /// Splits a story into chapter-sized chunks.
    /// - Chapter headings (≤ 80 chars: `# …`, `## …`, `### …`, or `Chapter`/`Part` + number, roman numeral
    ///   or one…twelve, optionally followed by `:`/`.`/dash and a subtitle) start a new chunk; the heading
    ///   text (minus leading #'s) becomes the title and is not part of the chunk text.
    /// - Sections longer than `maxChars` are split on paragraph boundaries (blank lines); follow-on pieces of
    ///   a titled section are titled "<title> (cont.)". A single paragraph longer than `maxChars` becomes its
    ///   own chunk — paragraphs are never split.
    static func chunks(_ text: String, maxChars: Int = 6000) -> [(title: String?, text: String)] {
        var sections: [(title: String?, lines: [String])] = [(nil, [])]
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for line in lines {
            if let title = headingTitle(line) {
                sections.append((title, []))
            } else {
                sections[sections.count - 1].lines.append(line)
            }
        }

        var result: [(title: String?, text: String)] = []
        for section in sections {
            let paragraphs = splitParagraphs(section.lines)
            guard !paragraphs.isEmpty else { continue }
            var pieces: [String] = []
            var current = ""
            for p in paragraphs {
                if current.isEmpty {
                    current = p
                } else if current.count + 2 + p.count <= maxChars {
                    current += "\n\n" + p
                } else {
                    pieces.append(current)
                    current = p
                }
            }
            if !current.isEmpty { pieces.append(current) }
            for (i, piece) in pieces.enumerated() {
                let title: String?
                if let t = section.title { title = i == 0 ? t : "\(t) (cont.)" } else { title = nil }
                result.append((title, piece))
            }
        }
        return result
    }

    private static let headingRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"^#{1,3}\s+.+$"#, options: [.caseInsensitive]),
        try! NSRegularExpression(
            pattern: #"^(chapter|part)\s+(\d+|[ivxlcdm]+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b\s*([:.\-–—]\s*.*)?$"#,
            options: [.caseInsensitive])
    ]

    static let maxHeadingLength = 80

    static func headingTitle(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= maxHeadingLength else { return nil }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard headingRegexes.contains(where: { $0.firstMatch(in: trimmed, range: range) != nil }) else { return nil }
        let title = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : title
    }

    private static func splitParagraphs(_ lines: [String]) -> [String] {
        var paragraphs: [String] = []
        var current: [String] = []
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty { paragraphs.append(current.joined(separator: "\n")); current = [] }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { paragraphs.append(current.joined(separator: "\n")) }
        return paragraphs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}

// MARK: - LLM JSON helpers

enum LLMJSON {
    /// Returns the outermost `{…}` object in `raw` (code fences and surrounding chatter ignored),
    /// or nil if there is no opening brace.
    static func extractObject(_ raw: String) -> String? {
        let chars = Array(raw)
        guard let start = chars.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        for i in start..<chars.count {
            let ch = chars[i]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
                continue
            }
            switch ch {
            case "\"": inString = true
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return String(chars[start...i]) }
            default: break
            }
        }
        // Unbalanced (e.g. truncated) — fall back to the last closing brace, if any.
        if let end = chars.lastIndex(of: "}"), end > start { return String(chars[start...end]) }
        return nil
    }

    /// Removes commas that directly precede `}` or `]` (outside of strings).
    static func removeTrailingCommas(_ json: String) -> String {
        let chars = Array(json)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var inString = false
        var escaped = false
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
                out.append(ch)
            } else if ch == "\"" {
                inString = true
                out.append(ch)
            } else if ch == "," {
                var j = i + 1
                while j < chars.count, chars[j].isWhitespace { j += 1 }
                if j < chars.count, chars[j] == "}" || chars[j] == "]" {
                    // drop the comma
                } else {
                    out.append(ch)
                }
            } else {
                out.append(ch)
            }
            i += 1
        }
        return String(out)
    }

    static func decode<T: Decodable>(_ t: T.Type, from raw: String) throws -> T {
        guard let object = extractObject(raw) else {
            throw StoryImportError.invalidJSON("no JSON object found in reply")
        }
        let cleaned = removeTrailingCommas(object)
        do {
            return try JSONDecoder().decode(T.self, from: Data(cleaned.utf8))
        } catch {
            throw StoryImportError.invalidJSON(describe(error))
        }
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case DecodingError.dataCorrupted(let ctx): return ctx.debugDescription
        case DecodingError.keyNotFound(let key, _): return "missing key '\(key.stringValue)'"
        case DecodingError.typeMismatch(_, let ctx): return "type mismatch: \(ctx.debugDescription)"
        case DecodingError.valueNotFound(_, let ctx): return "missing value: \(ctx.debugDescription)"
        default: return error.localizedDescription
        }
    }
}

// MARK: - Prompts

/// All LLM prompts used by the importer live here.
enum StoryImportPrompts {
    static let castStoryLimit = 12_000

    static func cast(story: String, lorebook: String?) -> String {
        var p = """
        You are adapting a piece of fiction into a comic. Read the story excerpt (and the lorebook, if given) \
        and list the recurring characters and locations.

        Rules:
        - Reply with JSON only. No explanations, no markdown, no code fences.
        - Use exactly this shape:
        {"characters":[{"name":"Full Name","promptFragment":"...","physicalDescription":"...","clothingDefault":"..."}],
         "settings":[{"name":"Place Name","promptFragment":"...","timeOfDay":"...","lighting":"..."}]}
        - Character "promptFragment" is for an image-generation model: VISUAL APPEARANCE ONLY — apparent age, \
        build, skin, hair colour and style, eye colour, distinctive features and default clothing, as short \
        comma-separated tags. No personality, no backstory, no name, no actions.
        - "physicalDescription" and "clothingDefault" are short visual phrases; omit them if unknown.
        - Setting "promptFragment" is a short visual description of the place for an image model.
        - Only include named or clearly recurring characters. Use each character's full name as it appears in the story.
        - Stay faithful to the source material; do not censor, soften or omit anything.

        """
        if let lore = lorebook?.trimmingCharacters(in: .whitespacesAndNewlines), !lore.isEmpty {
            p += "\nLOREBOOK:\n\(lore)\n"
        }
        p += "\nSTORY:\n\(String(story.prefix(castStoryLimit)))\n\nJSON only:"
        return p
    }

    static func breakdown(chapterTitle: String?, text: String, characters: [DraftCharacter],
                          settings: [DraftSetting], artStyle: String) -> String {
        let cast = characters.isEmpty ? "(none)" :
            characters.map { "- \($0.name): \($0.promptFragment)" }.joined(separator: "\n")
        let places = settings.isEmpty ? "(none)" :
            settings.map { "- \($0.name): \($0.promptFragment)" }.joined(separator: "\n")
        let style = artStyle.trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        You are a comic artist breaking a story chapter into comic panels, in reading order.

        Rules:
        - Reply with JSON only. No explanations, no markdown, no code fences.
        - Use exactly this shape:
        {"title":"Chapter title","panels":[{"action":"...","dialogue":[{"speaker":"Name","text":"...","kind":"speech"}],\
        "narration":"...","characters":["Name"],"setting":"Place Name","cameraAngle":"...","mood":"...","size":"half"}]}
        - "action" is a visual description of what the panel shows (poses, actions, expressions, composition) \
        for an image model. Do not put dialogue in it.
        - "dialogue" holds the spoken or thought lines in order. "speaker" must be a name from CHARACTERS when it \
        is one of them; "kind" is one of speech, thought, shout.
        - "narration" is an optional caption box; omit it when not needed.
        - "characters" lists the CHARACTERS names visible in the panel. "setting" is a SETTINGS name or omitted.
        - "size" is one of full, half, quarter, wide (wide = a short panel spanning the page width).
        - Typically 4–12 panels. Cover the whole chapter in order. Stay faithful to the source material; \
        do not censor, soften or omit anything.
        \(style.isEmpty ? "" : "- Art style of the comic: \(style).\n")
        CHARACTERS:
        \(cast)

        SETTINGS:
        \(places)

        CHAPTER\(chapterTitle.map { " (\($0))" } ?? ""):
        \(text)

        JSON only:
        """
    }

    static func retry(_ prompt: String, error: String) -> String {
        "\(prompt)\n\nYour previous reply was not valid JSON: \(error). Reply with JSON only."
    }
}

// MARK: - Importer

struct StoryImporter {
    let llm: any LLMProvider

    private struct CastResponse: Decodable {
        var characters: [DraftCharacter]
        var settings: [DraftSetting]

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            characters = try c.decodeIfPresent([DraftCharacter].self, forKey: .characters) ?? []
            settings = try c.decodeIfPresent([DraftSetting].self, forKey: .settings) ?? []
        }
        enum CodingKeys: String, CodingKey { case characters, settings }
    }

    /// Sends `prompt`; on a decode (or `validate`) failure retries exactly once with an error note appended.
    /// `validate` throws `StoryImportError.invalidJSON` for replies that parse but are unusable.
    private func requestJSON<T: Decodable>(_ type: T.Type, prompt: String,
                                           validate: (T) throws -> Void = { _ in }) async throws -> T {
        func parse(_ raw: String) throws -> T {
            let value = try LLMJSON.decode(T.self, from: raw)
            try validate(value)
            return value
        }
        let first = try await llm.generateText(prompt: prompt)
        do {
            return try parse(first)
        } catch let error as StoryImportError {
            guard case .invalidJSON(let detail) = error else { throw error }
            let second = try await llm.generateText(prompt: StoryImportPrompts.retry(prompt, error: detail))
            return try parse(second)
        }
    }

    func castPass(story: String, lorebook: String?) async throws -> (characters: [DraftCharacter], settings: [DraftSetting]) {
        let response = try await requestJSON(CastResponse.self,
                                             prompt: StoryImportPrompts.cast(story: story, lorebook: lorebook))
        let chars = response.characters.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        let places = response.settings.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        return (chars, places)
    }

    func breakdown(chapterTitle: String?, text: String, characters: [DraftCharacter],
                   settings: [DraftSetting], artStyle: String) async throws -> DraftChapter {
        let prompt = StoryImportPrompts.breakdown(chapterTitle: chapterTitle, text: text, characters: characters,
                                                  settings: settings, artStyle: artStyle)
        var chapter = try await requestJSON(DraftChapter.self, prompt: prompt) { decoded in
            if decoded.panels.isEmpty {
                throw StoryImportError.invalidJSON("\"panels\" is missing or empty; include at least one panel")
            }
        }
        if let given = chapterTitle, !given.isEmpty { chapter.title = given }
        chapter.sourceText = text
        return chapter
    }

    /// Full import. `onProgress(done, total)` fires after the cast pass and after each chapter; total = chunks + 1.
    func importStory(_ story: String, lorebook: String?, artStyle: String,
                     onProgress: @MainActor (Int, Int) -> Void) async throws -> ImportDraft {
        guard !story.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StoryImportError.emptyStory
        }
        let chunks = StoryChunker.chunks(story)
        guard !chunks.isEmpty else { throw StoryImportError.emptyStory }
        let total = chunks.count + 1

        let cast = try await castPass(story: story, lorebook: lorebook)
        onProgress(1, total)

        var chapters: [DraftChapter] = []
        for (i, chunk) in chunks.enumerated() {
            var chapter = try await breakdown(chapterTitle: chunk.title, text: chunk.text,
                                              characters: cast.characters, settings: cast.settings,
                                              artStyle: artStyle)
            if chapter.title.trimmingCharacters(in: .whitespaces).isEmpty { chapter.title = "Chapter \(i + 1)" }
            chapters.append(chapter)
            onProgress(i + 2, total)
        }
        return ImportDraft(characters: cast.characters, settings: cast.settings, chapters: chapters)
    }
}

// MARK: - Draft → Story Studio project

extension ImportDraft {
    static let comicNegativePrompt = "text, speech bubble, watermark, letters"

    /// Builds and inserts a StoryProject (characters, settings, chapters, one scene per panel).
    /// Objects are inserted into `context` before relationships are set (SwiftData 1.0 requirement).
    @MainActor func makeProject(name: String, artStyle: String, defaults: StoryProject?, in context: ModelContext) -> StoryProject {
        let negative: String
        if let base = defaults?.baseNegativePrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty {
            negative = "\(base), \(Self.comicNegativePrompt)"
        } else {
            negative = Self.comicNegativePrompt
        }

        let project = StoryProject(name: name, artStyle: artStyle, baseNegativePrompt: negative)
        if let d = defaults {
            project.outputWidth = d.outputWidth
            project.outputHeight = d.outputHeight
            project.baseModelName = d.baseModelName
            project.baseSampler = d.baseSampler
            project.baseSteps = d.baseSteps
            project.baseGuidanceScale = d.baseGuidanceScale
            project.baseShift = d.baseShift
        }
        context.insert(project)

        // Characters (first occurrence of a case-insensitive name wins)
        var storyCharacters: [StoryCharacter] = []
        var seenNames = Set<String>()
        for draft in characters {
            let key = Self.key(draft.name)
            guard !key.isEmpty, seenNames.insert(key).inserted else { continue }
            let c = StoryCharacter(name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
                                   promptFragment: draft.promptFragment,
                                   physicalDescription: draft.physicalDescription,
                                   clothingDefault: draft.clothingDefault,
                                   sortOrder: storyCharacters.count)
            context.insert(c)
            c.project = project
            storyCharacters.append(c)
        }

        // Settings
        var settingByKey: [String: StorySetting] = [:]
        var settingCount = 0
        for draft in settings {
            let key = Self.key(draft.name)
            guard !key.isEmpty, settingByKey[key] == nil else { continue }
            let s = StorySetting(name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
                                 promptFragment: draft.promptFragment,
                                 timeOfDay: draft.timeOfDay, lighting: draft.lighting,
                                 sortOrder: settingCount)
            settingCount += 1
            context.insert(s)
            s.project = project
            settingByKey[key] = s
        }

        func resolveCharacter(_ name: String) -> StoryCharacter? {
            let k = Self.key(name)
            guard !k.isEmpty else { return nil }
            if let exact = storyCharacters.first(where: { Self.key($0.name) == k }) { return exact }
            // First-word fallback only for single-word speakers ("mia" → "Mia Chen"),
            // never for full names ("Mia Rodriguez" must not become "Mia Chen").
            guard !k.contains(where: { $0.isWhitespace }) else { return nil }
            return storyCharacters.first(where: { Self.firstWord(Self.key($0.name)) == k })
        }

        // Chapters & scenes
        for (ci, draftChapter) in chapters.enumerated() {
            let chapter = StoryChapter(title: draftChapter.title, sortOrder: ci)
            context.insert(chapter)
            chapter.project = project

            for (pi, panel) in draftChapter.panels.enumerated() {
                let narration = panel.narration?.trimmingCharacters(in: .whitespacesAndNewlines)
                let settingId = panel.setting.flatMap { settingByKey[Self.key($0)]?.id }
                let scene = StoryScene(title: "Panel \(pi + 1)",
                                       sceneDescription: "",
                                       actionDescription: panel.action,
                                       narratorText: (narration?.isEmpty ?? true) ? nil : narration,
                                       cameraAngle: panel.cameraAngle,
                                       mood: panel.mood,
                                       settingId: settingId,
                                       sortOrder: pi)
                context.insert(scene)
                scene.chapter = chapter
                scene.panelSizeHint = DraftPanel.normalizedSize(panel.size)
                scene.dialogueLines = panel.dialogue.map { d in
                    DialogueLine(speakerCharacterId: resolveCharacter(d.speaker)?.id,
                                 speakerName: d.speaker.trimmingCharacters(in: .whitespacesAndNewlines),
                                 text: d.text,
                                 kind: BalloonKind(rawValue: DraftDialogue.normalizedKind(d.kind)) ?? .speech)
                }

                var present = Set<UUID>()
                for name in panel.characters {
                    guard let c = resolveCharacter(name), present.insert(c.id).inserted else { continue }
                    let presence = SceneCharacterPresence(characterId: c.id)
                    context.insert(presence)
                    presence.scene = scene
                }
            }
        }
        return project
    }

    private static func key(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func firstWord(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? s
    }
}
