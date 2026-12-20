import SwiftUI

/// Whether the build steps of the current frame share one note (NOTES-14): in the View menu
/// and, on iPhone and iPad, the toolbar's Notes menu, below the Notes choice. Off where no
/// text notes are shown, so
/// the effect is always visible. Turning it on asks before different notes are combined.
struct FrameNotesMenuItems: View {
    let session: PresentationSession?

    var body: some View {
        Toggle("Share Notes Between Build Steps", isOn: isShared)
            .disabled(notes?.canShare(page: page) != true)
    }

    private var page: Int { session?.currentPage ?? 0 }

    private var notes: NotesModel? {
        guard let session, session.layout.isVisible(.notes), session.showsTextNotes,
              !session.drawing.isActive
        else { return nil }
        return session.notes
    }

    private var isShared: Binding<Bool> {
        Binding {
            session?.notes.isShared(page: page) ?? false
        } set: {
            notes?.setShared($0, page: page)
        }
    }
}

extension View {
    /// Asks before the different notes of a frame's build steps become one.
    func combineNotesConfirmation(_ notes: NotesModel) -> some View {
        modifier(CombineNotesConfirmation(notes: notes))
    }
}

private struct CombineNotesConfirmation: ViewModifier {
    @Bindable var notes: NotesModel

    func body(content: Content) -> some View {
        content.queuedPresentation($notes.confirmsCombining.isPresented) { view, isPresented in
            view.alert(
                Text("Combine the Notes of These Build Steps?"),
                isPresented: isPresented,
                presenting: notes.confirmsCombining
            ) { page in
                Button("Combine Notes") { notes.combine(page: page) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The build steps of this slide have different notes. They become one note that all steps share. This can’t be undone.")
            }
        }
    }
}
