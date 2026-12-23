import SlidePilotCore
import SwiftUI

extension View {
    /// Asks the engine's question about the document's PDF (SYNC-04): whether to use the notes
    /// and drawings of a synced deck that seem to belong to it. Only in this document's window,
    /// through the window's queue like the offer of NOTES-12, so never on top of another alert.
    /// The engine decides when a question exists, NOTES-12 included; this only shows it.
    func syncQuestionAlert(_ session: PresentationSession) -> some View {
        modifier(SyncQuestionAlert(companion: session.companion))
    }
}

private struct SyncQuestionAlert: ViewModifier {
    let companion: DocumentCompanion
    /// Missing in snapshots and previews, which then never ask.
    @Environment(SyncService.self) private var sync: SyncService?
    @State private var prompt = SyncQuestionPrompt()

    private var question: SyncJoinQuestion? {
        guard let sync else { return nil }
        return prompt.question(forEntry: companion.entry?.id, in: sync.questions)
    }

    func body(content: Content) -> some View {
        content
            // A withdrawn question closes the alert without an answer: the binding turns false.
            .queuedPresentation(Binding(get: { question != nil }, set: { _ in })) { view, isPresented in
                view.alert(
                    Text("Use Synced Data for This PDF?"),
                    isPresented: isPresented,
                    presenting: question
                ) { question in
                    Button("Use Together") {
                        send(.useTogether, to: question)
                    }
                    // Escape and the cancel button: the engine knows no "not now".
                    Button("Keep Separate", role: .cancel) {
                        send(SyncQuestionAnswer.dismissal, to: question)
                    }
                } message: { question in
                    if question.joinsData {
                        Text("Notes and drawings synced from “\(question.fileName)” on another device seem to belong to this PDF. Using them together joins them with the notes and drawings of this PDF: nothing is deleted, and notes of the same page are kept together.")
                    } else {
                        Text("Notes and drawings synced from “\(question.fileName)” on another device seem to belong to this PDF. You can use them for this PDF.")
                    }
                }
            }
            .onChange(of: sync?.questions ?? []) { _, questions in
                prompt.questionsChanged(questions)
            }
    }

    /// The alert closes at once; the joined data arrives as a synced change.
    private func send(_ answer: SyncQuestionAnswer, to question: SyncJoinQuestion) {
        guard let sync else { return }
        prompt.willAnswer(question)
        Task {
            let isStillOpen = await sync.answer(question, with: answer)
            prompt.answerFinished(question, isStillOpen: isStillOpen)
        }
    }
}
