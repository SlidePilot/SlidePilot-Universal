import SlidePilotCore
import SwiftUI

extension View {
    /// Asks the engine's question about the document's PDF (SYNC-04): whether to use the notes
    /// and drawings of a synced deck that seem to belong to it. Only in this document's window,
    /// through the window's queue like the offer of NOTES-12, so never on top of another alert.
    /// The engine decides when a question exists, NOTES-12 included; this only shows it, but not
    /// during the talk (`PresentationSession.mayAskQuestions`): the alert would take the keyboard.
    func syncQuestionAlert(_ session: PresentationSession) -> some View {
        modifier(SyncQuestionAlert(session: session))
    }

    /// The alert for `question`; `nil` shows none, and a question that turns `nil` closes the
    /// alert without an answer.
    func syncQuestionAlert(
        _ question: SyncJoinQuestion?,
        answer: @escaping (SyncJoinQuestion, SyncQuestionAnswer) -> Void
    ) -> some View {
        queuedPresentation(Binding(get: { question != nil }, set: { _ in })) { view, isPresented in
            view.alert(
                Text("Use Synced Data for This PDF?"),
                isPresented: isPresented,
                presenting: question
            ) { question in
                // Joining two sets of data, or using the synced one for a PDF that has none,
                // with the words of NOTES-12.
                Button(question.joinsData ? LocalizedStringKey("Use Together") : LocalizedStringKey("Use Data")) {
                    answer(question, .useTogether)
                }
                // Escape and the cancel button: the engine knows no "not now".
                Button(question.joinsData ? LocalizedStringKey("Keep Separate") : LocalizedStringKey("Don’t Use"), role: .cancel) {
                    answer(question, SyncQuestionAnswer.dismissal)
                }
            } message: { question in
                if question.joinsData {
                    Text("Notes and drawings synced from “\(question.fileName)” seem to belong to this PDF. Use Together keeps both; nothing is deleted.")
                } else {
                    Text("Notes and drawings synced from “\(question.fileName)” on another device seem to belong to this PDF. You can use them for this PDF.")
                }
            }
        }
    }
}

private struct SyncQuestionAlert: ViewModifier {
    let session: PresentationSession
    /// Missing in snapshots and previews, which then never ask.
    @Environment(SyncService.self) private var sync: SyncService?
    @State private var prompt = SyncQuestionPrompt()

    private var question: SyncJoinQuestion? {
        guard let sync, session.mayAskQuestions else { return nil }
        return prompt.question(forEntry: session.companion.entry?.id, in: sync.questions)
    }

    func body(content: Content) -> some View {
        content
            .syncQuestionAlert(question) { question, answer in
                send(answer, to: question)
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
