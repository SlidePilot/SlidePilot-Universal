#if os(iOS)
import SwiftUI
import UIKit

extension View {
    /// Shows a system alert over the document browser while `question` has a value. The launch
    /// scene cannot present SwiftUI alerts, so this presents it from UIKit, like the settings sheet
    /// of the launch screen. The view it is applied to goes away when a document opens in its
    /// window, and the alert with it.
    ///
    /// `makeAlert` gets the question and an action that each of its buttons calls first.
    func launchAlert<Question: Equatable>(
        for question: @escaping () -> Question?,
        makeAlert: @escaping (Question, _ close: @escaping () -> Void) -> UIAlertController
    ) -> some View {
        modifier(LaunchAlert(currentQuestion: question, makeAlert: makeAlert))
    }
}

private struct LaunchAlert<Question: Equatable>: ViewModifier {
    let currentQuestion: () -> Question?
    let makeAlert: (Question, _ close: @escaping () -> Void) -> UIAlertController
    /// The alert on screen and the question it asks, so a changed question replaces it instead
    /// of stacking a second one, and never leaves one whose answer would do nothing.
    @State private var shown: UIAlertController?
    @State private var shownQuestion: Question?
    @State private var anchor = LaunchAlertAnchor()

    func body(content: Content) -> some View {
        let question = currentQuestion()
        content
            .background { LaunchAlertAnchorView(anchor: anchor) }
            .onDisappear { dismiss(animated: false) }
            .task(id: question) {
                await present(question)
            }
    }

    private func dismiss(animated: Bool) {
        shown?.dismiss(animated: animated)
        forget()
    }

    private func forget() {
        shown = nil
        shownQuestion = nil
    }

    private func present(_ question: Question?) async {
        // Withdrawn (answered elsewhere, no longer due): the alert goes too.
        guard let question else { return dismiss(animated: true) }
        // Another question: the old answer would do nothing, so ask again.
        if shownQuestion != question { dismiss(animated: false) }
        // Until answered: the browser may still be animating in at launch, remote mode or the
        // Pro offer may be up, and the system may take the alert away with what it was presented
        // over (no handler runs then). Each time, ask again once it can be presented.
        while !Task.isCancelled, currentQuestion() == question {
            if let alert = shown {
                if alert.presentingViewController == nil, !alert.isBeingPresented {
                    forget()
                } else {
                    try? await Task.sleep(for: .milliseconds(500))
                    continue
                }
            }
            // In this window: a document window next to it shows its alerts itself.
            if let scene = anchor.view?.window?.windowScene,
               let presenter = LaunchScreenPresenter.topViewController(in: scene), presenter.presentedViewController == nil,
               !presenter.isBeingPresented, Self.canAsk(over: presenter) {
                let alert = makeAlert(question, forget)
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
        !(presenter is UIAlertController) && (presenter as? LaunchScreenHosted)?.holdsQuestions != true
    }
}

/// Holds the view that tells which window the alert belongs to.
private final class LaunchAlertAnchor {
    weak var view: UIView?
}

private struct LaunchAlertAnchorView: UIViewRepresentable {
    let anchor: LaunchAlertAnchor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        anchor.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        anchor.view = view
    }
}
#endif
