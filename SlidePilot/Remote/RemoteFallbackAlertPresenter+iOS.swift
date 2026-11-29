#if os(iOS)
import UIKit

extension RemoteFallbackAlertPresenter {
    /// Whether an alert can be shown now: the app is in the foreground and nothing that
    /// cannot present is on top.
    var canPresentNow: Bool {
        alertHost() != nil
    }

    /// Shows the alert over the active window, like remote mode over the document browser.
    /// Returns how to dismiss it, or `nil` if it cannot be shown.
    func present(_ alert: RemoteService.FallbackAlert, for remote: RemoteService) -> (() -> Void)? {
        guard let host = alertHost() else { return nil }
        let controller: UIAlertController
        switch alert {
        case .pairing(let request):
            controller = UIAlertController(title: request.alertTitle, message: request.alertMessage, preferredStyle: .alert)
            controller.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak self] _ in
                remote.reject(request)
                self?.alertEnded(alert.id)
            })
            let pair = UIAlertAction(title: String(localized: "Pair"), style: .default) { [weak self] _ in
                remote.confirm(request)
                self?.alertEnded(alert.id)
            }
            controller.addAction(pair)
            controller.preferredAction = pair
        case .problem(let problem):
            controller = UIAlertController(title: problem.alertTitle, message: problem.alertMessage, preferredStyle: .alert)
            controller.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { [weak self] _ in
                remote.dropFallbackAlert(alert)
                self?.alertEnded(alert.id)
            })
        }
        host.present(controller, animated: true) { [weak self, weak controller] in
            // UIKit drops a presentation it cannot do without telling; nobody would see the code.
            guard controller?.presentingViewController == nil else { return }
            remote.dropFallbackAlert(alert)
            self?.alertEnded(alert.id)
        }
        return { [weak self, weak controller] in
            // Already gone, or going after an answer: its handler ends the alert.
            guard let controller, controller.presentingViewController != nil, !controller.isBeingDismissed else {
                self?.alertEnded(alert.id)
                return
            }
            controller.dismiss(animated: true) { self?.alertEnded(alert.id) }
        }
    }

    /// The top view controller, if it can present an alert now: not an alert itself and
    /// not in a transition.
    private func alertHost() -> UIViewController? {
        guard let top = LaunchScreenPresenter.topViewController(),
              !(top is UIAlertController),
              !top.isBeingDismissed, !top.isBeingPresented, top.transitionCoordinator == nil
        else { return nil }
        return top
    }
}
#endif
