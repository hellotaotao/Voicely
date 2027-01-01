import SwiftUI

/// An edit of a note's transcript in progress. It holds on to its note, so
/// leaving the page saves the edit where it belongs. A class, so that typing
/// does not redraw the page.
@MainActor
final class TranscriptEdit {
    let note: VoiceNote
    var text: String
    /// The transcript the edit started from, as stored and as shown in the
    /// chosen Chinese script.
    private var stored: String
    private var shown: String

    init(note: VoiceNote) {
        self.note = note
        stored = note.transcription
        shown = note.displayTranscription
        text = shown
    }

    /// The transcript changed underneath, for example through iCloud.
    var isOutdated: Bool { !note.isDeleted && note.transcription != stored }

    /// Keeps this edit although the transcript changed underneath it.
    func keepOverNewerText() {
        stored = note.transcription
        shown = stored
    }

    /// Writes the edit to the note. Untouched text is not written at all, and
    /// never over a newer transcript the user has not decided about.
    func save() {
        guard text != shown, !note.isDeleted, note.modelContext != nil, !isOutdated else { return }
        note.applyEditedTranscript(Self.merged(stored: stored, shown: shown, edited: text))
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            note.transcriptionModelIdentifier = nil
        }
        stored = note.transcription
        shown = text
        try? note.modelContext?.save()
    }

    /// The edit applied to the stored text. What the user left alone keeps the
    /// stored characters instead of the converted ones on screen.
    nonisolated static func merged(stored: String, shown: String, edited: String) -> String {
        guard stored != shown else { return edited }
        let source = Array(stored.utf16), old = Array(shown.utf16), new = Array(edited.utf16)
        guard source.count == old.count else { return edited }
        var result: [UInt16] = []
        var kept = 0
        for hunk in TranscriptTimeline.changedHunks(from: old, to: new) {
            result += source[kept..<hunk.old.lowerBound]
            result += new[hunk.new]
            kept = hunk.old.upperBound
        }
        result += source[kept...]
        // A change can split a surrogate pair; then the edit is saved as shown.
        let text = String(decoding: result, as: UTF16.self)
        return text.utf16.elementsEqual(result) ? text : edited
    }
}

/// The text itself. It scrolls on its own, so the cursor stays above the keyboard.
///
/// A plain text view that is filled once and never written to again: the page
/// redraws several times a second during playback, and a bound `TextEditor`
/// then loses keystrokes and interrupts input methods.
struct TranscriptEditor: UIViewRepresentable {
    let edit: TranscriptEdit
    /// Where the user was listening or searching, in UTF-16 units.
    let startLocation: Int?

    func makeCoordinator() -> Coordinator { Coordinator(edit: edit) }

    func makeUIView(context: Context) -> UITextView {
        let view = StartingTextView()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = TranscriptTypography.standard.lineSpacing
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.preferredFont(forTextStyle: .body),
            .foregroundColor: UIColor(VoicelyTheme.textPrimary),
            .paragraphStyle: paragraph
        ]
        view.attributedText = NSAttributedString(string: edit.text, attributes: attributes)
        view.typingAttributes = attributes
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.tintColor = UIColor(VoicelyTheme.accent)
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.accessibilityLabel = String(localized: "Edit Text")
        view.accessibilityIdentifier = AccessibilityIdentifiers.Detail.transcriptEditor
        view.startLocation = startLocation
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        private let edit: TranscriptEdit

        init(edit: TranscriptEdit) { self.edit = edit }

        func textViewDidChange(_ textView: UITextView) { edit.text = textView.text }
    }

    /// Scrolls to where the edit starts once it has a size.
    private final class StartingTextView: UITextView {
        var startLocation: Int?

        override func layoutSubviews() {
            super.layoutSubviews()
            guard window != nil, bounds.height > 0, let location = startLocation else { return }
            startLocation = nil
            guard location > 0, location <= textStorage.length else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                selectedRange = NSRange(location: location, length: 0)
                becomeFirstResponder()
                scrollRangeToVisible(selectedRange)
            }
        }
    }
}
