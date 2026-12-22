import SwiftUI

/// The draft owns only the title. Never write a transcript or its timeline on rename.
struct EditableNoteTitle: View {
    let note: VoiceNote
    let compact: Bool
    let searchQuery: String
    let canRename: Bool
    var isRecording = false

    @State private var editing = false
    @State private var draft = ""
    @State private var original = ""
    @FocusState private var focused: Bool

    private var title: String {
        if isRecording && !note.titleWasManuallyEdited { return String(localized: "New Recording") }
        let stored = note.displayTitle
        guard compact, stored.hasSuffix("…"), !note.titleWasManuallyEdited else { return stored }
        let prefix = String(note.transcription.drop(while: { $0.isWhitespace }).prefix(160))
        return VoiceNoteAutoTitle.detailTitle(stored, transcript: ChineseScriptSetting.shared.display(prefix),
                                              manual: note.titleWasManuallyEdited)
    }

    private var font: Font {
        VoicelyTypography.noteTitle(compact: compact)
    }

    var body: some View {
        Group {
            if editing {
                VStack(alignment: .trailing, spacing: 4) {
                    TextField("Note title", text: $draft, axis: .vertical)
                        .lineLimit(1...5)
                        .font(font)
                        .textFieldStyle(.roundedBorder)
                        .focused($focused)
                        .task { focused = true }
                        .onSubmit(save)
                        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.title)
                    HStack(spacing: 16) {
                        Button("Cancel") { editing = false }
                            .foregroundStyle(.secondary)
                        Button("Done", action: save)
                            .fontWeight(.semibold)
                            .disabled(cleaned.isEmpty)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(VoicelyTheme.accent)
                    .frame(minHeight: 44)
                }
            } else {
                let name = title
                HStack(alignment: .lastTextBaseline, spacing: 6) {
                    Text(searchQuery.isEmpty ? AttributedString(name)
                         : NoteSearch.highlighted(name, ranges: NoteSearch.ranges(of: searchQuery, in: name)))
                        .font(font)
                        .tracking(compact ? -0.55 : 0)
                        .lineLimit(compact ? 2 : 3)
                        .lineSpacing(compact ? 0 : 2)
                        .foregroundStyle(VoicelyTheme.textPrimary)
                        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.title)
                        .onTapGesture { begin() }
                    if canRename {
                        Button(action: begin) {
                            Image(systemName: "pencil")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(VoicelyTheme.textSecondary)
                                .padding(10)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(-10)
                        .accessibilityLabel("Rename \(name)")
                        .accessibilityIdentifier(AccessibilityIdentifiers.Detail.editButton)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: canRename) { _, allowed in if !allowed { editing = false } }
        .onChange(of: note.title) { _, _ in editing = false }
    }

    private var cleaned: String {
        draft.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func begin() {
        guard canRename else { return }
        original = title
        draft = original
        editing = true
    }

    private func save() {
        guard canRename, !cleaned.isEmpty else { return }
        if cleaned != original && original == title {
            note.title = cleaned
            note.titleWasManuallyEdited = true
        }
        editing = false
    }
}
