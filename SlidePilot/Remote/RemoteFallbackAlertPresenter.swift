import Foundation
import Observation

/// Shows the remote's pairing code and pairing problem in a standard system alert while no
/// view shows them (REM-02): over the document browser on iPad and iPhone, whose launch
/// scene cannot present SwiftUI alerts, and app-modal on a Mac without a window.
///
/// It mirrors `RemoteService.fallbackAlert`: the alert goes away when a view takes over or
/// the request's connection ended, so a code never shows twice or outlives its request.
/// The platform files present and dismiss the alert.
final class RemoteFallbackAlertPresenter {
    private(set) weak var remote: RemoteService?
    /// The alert on screen, or on its way off.
    private var shown: RemoteService.FallbackAlert?
    /// Takes the shown alert away without an answer; `nil` once that started.
    private var dismissShown: (() -> Void)?
    private var task: Task<Void, Never>?

    init(remote: RemoteService) {
        self.remote = remote
        task = Task { [weak self, weak remote] in
            for await _ in Observations({ remote?.fallbackAlert?.id }) {
                guard let self else { return }
                update()
            }
        }
    }

    isolated deinit {
        task?.cancel()
    }

    /// Whether a pairing code can be shown: now, or after the alert that is on screen. Codes
    /// queue behind it, as they do in a view.
    var canPresent: Bool {
        shown != nil || canPresentNow
    }

    /// Brings the alert on screen in line with what the service wants shown.
    private func update() {
        guard let remote else { return }
        let alert = remote.fallbackAlert
        if let shown {
            // The next alert shows once this one is gone (`alertEnded`).
            if shown.id != alert?.id, let dismiss = dismissShown {
                dismissShown = nil
                // A problem that a new pairing code replaces was seen; it must not come
                // back after the code. A view that takes over (no alert here) shows it.
                if case .problem = shown, alert != nil { remote.dropFallbackAlert(shown) }
                dismiss()
            }
            return
        }
        guard let alert else { return }
        // Set first: presenting can fail and end the alert right away.
        shown = alert
        if let dismiss = present(alert, for: remote) {
            dismissShown = dismiss
        } else {
            shown = nil
            remote.dropFallbackAlert(alert)
        }
    }

    /// The alert with this ID is off the screen, answered or dismissed. Does nothing for an
    /// alert that already ended, so an answer and a dismissal at the same time count once.
    func alertEnded(_ id: UUID) {
        guard shown?.id == id else { return }
        shown = nil
        dismissShown = nil
        update()
    }
}
