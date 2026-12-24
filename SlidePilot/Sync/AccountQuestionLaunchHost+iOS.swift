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
    /// The alert on screen and the question it asks, so a changed question replaces it instead
    /// of stacking a second one, and never leaves one whose answer would do nothing.
    @State private var shown: UIAlertController?
    @State private var shownQuestion: SyncAccountQuestion?

    private var question: SyncAccountQuestion? {
        guard let sync, sync.accountQuestionHosts.shows(hostID) else { return nil }
        return sync.accountQuestion
    }

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                guard let sync else { return MissingService.report(SyncService.self, in: Self.self) }
                sync.accountQuestionHosts.register(hostID)
            }
            .onDisappear {
                sync?.accountQuestionHosts.unregister(hostID)
                shown?.dismiss(animated: false)
                shown = nil
                shownQuestion = nil
            }
            .task(id: question) {
                await present(question)
            }
            #if DEBUG
            .onAppear { sync?.applyDebugLaunchArgument() }
            #endif
    }

    private func present(_ question: SyncAccountQuestion?) async {
        guard let question, let sync else {
            // Withdrawn by the engine (answered elsewhere, sync off): the alert goes too.
            shown?.dismiss(animated: true)
            shown = nil
            shownQuestion = nil
            return
        }
        if let alert = shown, shownQuestion != question {
            // Another count or account: the old answer would do nothing, so ask again.
            alert.dismiss(animated: false)
            shown = nil
            shownQuestion = nil
        }
        // Until answered: the browser may still be animating in at launch, remote mode or the
        // Pro offer may be up, and the system may take the alert away with what it was presented
        // over (no handler runs then). Each time, ask again once it can be presented.
        while !Task.isCancelled, self.question == question {
            if let alert = shown {
                if alert.presentingViewController == nil, !alert.isBeingPresented {
                    shown = nil
                    shownQuestion = nil
                } else {
                    try? await Task.sleep(for: .milliseconds(500))
                    continue
                }
            }
            if let presenter = LaunchScreenPresenter.topViewController(), presenter.presentedViewController == nil,
               !presenter.isBeingPresented, Self.canAsk(over: presenter) {
                let alert = Self.alert(for: question) { takesOver in
                    shown = nil
                    shownQuestion = nil
                    sync.answer(question, takesOver: takesOver)
                }
                shown = alert
                shownQuestion = question
                presenter.present(alert, animated: true)
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    /// Never over another alert, and not over remote mode, which is full screen while a
    /// presentation is controlled, or over the Pro offer: the question waits until they close.
    private static func canAsk(over presenter: UIViewController) -> Bool {
        !(presenter is UIAlertController)
            && !(presenter is UIHostingController<HostedRoot<RemoteControlView>?>)
            && !(presenter is UIHostingController<HostedRoot<ProOfferView>?>)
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
