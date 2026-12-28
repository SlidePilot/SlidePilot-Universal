#if os(iOS)
import SlidePilotCore
import SwiftUI
import UIKit

/// The once-question about another account's documents (SYNC-08) over the document browser. An open
/// document window asks instead: the browser's host goes away when a document opens in its window.
struct AccountQuestionLaunchHost: View {
    @Environment(SyncService.self) private var sync: SyncService?
    @Environment(SessionRegistry.self) private var registry: SessionRegistry?
    @State private var hostID = UUID()

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                guard let sync else { return MissingService.report(SyncService.self, in: Self.self) }
                sync.accountQuestionHosts.register(hostID)
            }
            .onDisappear { sync?.accountQuestionHosts.unregister(hostID) }
            .launchAlert(for: { sync?.accountQuestion(for: hostID, sessions: registry) }) { question, close in
                Self.alert(for: question) { takesOver in
                    close()
                    sync?.answer(question, takesOver: takesOver)
                }
            }
            #if DEBUG
            .onAppear { sync?.applyDebugLaunchArgument() }
            #endif
    }

    private static func alert(for question: SyncAccountQuestion, answer: @escaping (Bool) -> Void) -> UIAlertController {
        let alert = UIAlertController(
            title: String(localized: AccountQuestionText.title),
            message: String(localized: AccountQuestionText.message(count: question.count)),
            preferredStyle: .alert
        )
        let takeOver = UIAlertAction(title: String(localized: AccountQuestionText.takeOver), style: .default) { _ in answer(true) }
        alert.addAction(takeOver)
        alert.addAction(UIAlertAction(title: String(localized: AccountQuestionText.notNow), style: .cancel) { _ in answer(false) })
        alert.preferredAction = takeOver
        return alert
    }
}
#endif
