import SlidePilotCore
import SwiftUI

extension View {
    /// Asks once whether documents of another iCloud account sync with the current one
    /// (SYNC-08), through the window's queue. Every window that can ask applies it; only the one
    /// that registered first shows the alert (`AccountQuestionHosts`).
    func accountQuestionAlert() -> some View {
        modifier(AccountQuestionAlert())
    }

    /// The alert for `question`; `nil` shows none.
    func accountQuestionAlert(
        _ question: SyncAccountQuestion?,
        answer: @escaping (SyncAccountQuestion, _ takesOver: Bool) -> Void
    ) -> some View {
        queuedPresentation(Binding(get: { question != nil }, set: { _ in })) { view, isPresented in
            view.alert(
                Text(AccountQuestionText.title),
                isPresented: isPresented,
                presenting: question
            ) { question in
                // The default, like the `preferredAction` of the document browser's alert.
                Button(AccountQuestionText.takeOver) {
                    answer(question, true)
                }
                .keyboardShortcut(.defaultAction)
                // Also Escape: the documents stay on this device, and this account never asks again.
                Button(AccountQuestionText.notNow, role: .cancel) {
                    answer(question, false)
                }
            } message: { question in
                Text(AccountQuestionText.message(count: question.count))
            }
        }
    }
}

/// The words of the question, shared by the SwiftUI alert and the one of the document browser.
enum AccountQuestionText {
    static let title = LocalizedStringResource("Sync Documents with This iCloud Account?")
    static let takeOver = LocalizedStringResource("Sync with This Account")
    static let notNow = LocalizedStringResource("Not Now")

    static func message(count: Int) -> LocalizedStringResource {
        LocalizedStringResource("\(count) documents were synced with another iCloud account. Sync them with the iCloud account you’re signed in to now? Not Now keeps them on this device without syncing, and you won’t be asked again for this iCloud account.")
    }
}

private struct AccountQuestionAlert: ViewModifier {
    /// Missing in snapshots and previews, which then never ask.
    @Environment(SyncService.self) private var sync: SyncService?
    @State private var hostID = UUID()

    private var question: SyncAccountQuestion? {
        guard let sync, sync.accountQuestionHosts.shows(hostID) else { return nil }
        return sync.accountQuestion
    }

    func body(content: Content) -> some View {
        content
            .accountQuestionAlert(question) { question, takesOver in
                sync?.answer(question, takesOver: takesOver)
            }
            .onAppear { sync?.accountQuestionHosts.register(hostID) }
            .onDisappear { sync?.accountQuestionHosts.unregister(hostID) }
    }
}
