import SwiftUI

/// Whether the build steps of the current frame share one note (NOTES-14): in the View menu
/// and the toolbar's Layout menu, below Notes Mode. Off where no text notes are shown, so
/// the effect is always visible.
struct FrameNotesMenuItems: View {
    let session: PresentationSession?

    var body: some View {
        Toggle("Share Notes Between Build Steps", isOn: isShared)
            .disabled(notes?.canShare(page: page) != true)
        Button("Combine Notes of Build Steps…") { notes?.askToCombine(page: page) }
            .disabled(notes?.canCombine(page: page) != true)
    }

    private var page: Int { session?.currentPage ?? 0 }

    private var notes: NotesModel? {
        guard let session, session.layout.isVisible(.notes), session.splitNotesRegion == nil,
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
        content.alert(
            Text("Combine the Notes of These Build Steps?"),
            isPresented: $notes.confirmsCombining.isPresented,
            presenting: notes.confirmsCombining
        ) { page in
            Button("Combine Notes") { notes.combine(page: page) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The build steps of this slide have different notes. They become one note that all steps share. This can’t be undone.")
        }
    }
}
