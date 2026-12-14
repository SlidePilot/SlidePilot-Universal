import SlidePilotCore
import SwiftUI

/// The notes the PDF stores as text annotations for the current page (NOTES-15): plain,
/// read-only text that can be selected and copied. Read again on every reload (DOC-08).
struct EmbeddedNotesView: View {
    let session: PresentationSession

    var body: some View {
        Group {
            if let text = session.embeddedNotes.text(forPage: session.currentPage) {
                ScrollView {
                    // Verbatim: the notes are plain text, without Markdown (NOTES-15).
                    Text(verbatim: text)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Where the text notes start, so switching sources keeps the text
                        // in place.
                        .padding(Self.textInsets)
                }
                // A new page starts at the top.
                .id(session.currentPage)
            } else {
                ContentUnavailableView {
                    Label("No Embedded Notes", systemImage: "doc.text")
                } description: {
                    if session.embeddedNotes.isEmpty {
                        Text("This PDF has no notes stored as text annotations.")
                    } else {
                        Text("This slide has no notes in the PDF.")
                    }
                }
            }
        }
        // Both states fill the slot, so the box does not change size between slides.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Self.background)
        // The same frame as the text notes editor's (`NotesEditor`). Custom UI (ADR 0010)
        // only in that it mirrors the editor's clip and edge.
        .clipShape(.rect(cornerRadius: 8))
        #if os(macOS)
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(.separator)
        }
        #endif
    }

    /// The text notes' insets, with the same space below the last line as above the first.
    private static let textInsets: EdgeInsets = {
        var insets = NotesTextView.textInsets
        insets.bottom = insets.top
        return insets
    }()

    /// The text notes' background (`NotesTextView`).
    #if os(macOS)
    private static let background = Color(nsColor: .textBackgroundColor)
    #else
    private static let background = Color(uiColor: .secondarySystemBackground)
    #endif
}
