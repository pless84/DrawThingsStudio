import SwiftUI
import SwiftData

/// Story Studio's Script column: the chapter's original story text, for reference while editing
/// panels. Filled on import ("New Comic from Story…"); editable so text can be pasted into
/// chapters made by hand or imported before the script was kept.
struct ChapterScriptView: View {
    @Bindable var chapter: StoryChapter
    let onClose: () -> Void

    private var scriptBinding: Binding<String> {
        Binding(
            get: { chapter.scriptText ?? "" },
            set: { chapter.scriptText = $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    NeuSectionHeader("Script", icon: "doc.text")
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.caption)
                    }
                    .buttonStyle(NeumorphicIconButtonStyle())
                    .help("Hide script")
                    .accessibilityLabel("Hide script")
                    .accessibilityIdentifier("storyStudio.closeScript")
                }
                Text(chapter.title)
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)
                    .lineLimit(1)
            }
            .padding(12)

            Divider()

            ZStack(alignment: .topLeading) {
                TextEditor(text: scriptBinding)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .accessibilityLabel("Original script for \(chapter.title)")
                    .accessibilityIdentifier("storyStudio.scriptText")
                if (chapter.scriptText ?? "").isEmpty {
                    Text("No original script for this chapter. Paste the story text here to keep it for reference.")
                        .font(.callout)
                        .foregroundColor(.neuTextSecondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }
            .neuInset(cornerRadius: 8)
            .padding(12)
        }
        .neuBackground()
    }
}
