#if os(iOS)
import SlidePilotCore
import SwiftUI
import UIKit

/// The once-question about another account's documents (SYNC-08) over the document browser.
/// The launch scene cannot present SwiftUI alerts, so this presents the system alert from UIKit,
/// like the settings sheet of the launch screen. An open document window asks instead: the
/// browser's host goes away when a document opens in its window.
struct AccountQuestionLaunchHost: View {
    @Environment(SyncService.self) private var sync: SyncService?
    @State private var hostID = UUID()
    /// The alert on screen, so a changed count does not stack a second one.
    @State private var shown: UIAlertController?

    private var question: SyncAccountQuestion? {
        guard let sync, sync.accountQuestionHosts.shows(hostID) else { return nil }
        return sync.accountQuestion
    }

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { sync?.accountQuestionHosts.register(hostID) }
            .onDisappear {
                sync?.accountQuestionHosts.unregister(hostID)
                shown?.dismiss(animated: false)
                shown = nil
            }
            .task(id: question) {
                await present(question)
            }
    }

    private func present(_ question: SyncAccountQuestion?) async {
        guard let question, let sync else {
            // Withdrawn by the engine (answered elsewhere, sync off): the alert goes too.
            shown?.dismiss(animated: true)
            shown = nil
            return
        }
        guard shown == nil else { return }
        // The browser may still be animating in at launch; ask again until it can present.
        while !Task.isCancelled {
            if let presenter = LaunchScreenPresenter.topViewController(), presenter.presentedViewController == nil,
               !presenter.isBeingPresented, !(presenter is UIAlertController) {
                let alert = Self.alert(for: question) { takesOver in
                    shown = nil
                    sync.answer(question, takesOver: takesOver)
                }
                shown = alert
                presenter.present(alert, animated: true)
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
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
