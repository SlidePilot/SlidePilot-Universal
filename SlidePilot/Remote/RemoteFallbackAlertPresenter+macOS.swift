#if os(macOS)
import AppKit

extension RemoteFallbackAlertPresenter {
    /// An app-modal alert needs no window, so a Mac with only its menu bar can show it.
    var canPresentNow: Bool { true }

    /// Shows the alert app-modal. Returns how to dismiss it.
    func present(_ alert: RemoteService.FallbackAlert, for remote: RemoteService) -> (() -> Void)? {
        let panel = NSAlert()
        switch alert {
        case .pairing(let request):
            panel.messageText = request.alertTitle
            panel.informativeText = request.alertMessage
            panel.addButton(withTitle: String(localized: "Pair"))
            // Escape cancels in every language, not only where the title is AppKit's own.
            panel.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        case .problem(let problem):
            panel.messageText = problem.alertTitle
            panel.informativeText = problem.alertMessage
            panel.addButton(withTitle: String(localized: "OK"))
        }
        let modal = ModalAlert(panel: panel)
        // Later, so the modal loop does not hold up the caller, which also dismisses. Not
        // in a task: a modal loop run inside a main-actor job blocks every other main-actor
        // job until it ends, so the alert could never be taken away (e.g. when the
        // controller cancels). Run from the run loop, main-actor jobs run inside it.
        RunLoop.main.perform(inModes: [.default, .modalPanel]) { [weak self] in
            MainActor.assumeIsolated {
                let response = modal.run()
                switch (alert, response) {
                case (_, nil): break
                case (.pairing(let request), .alertFirstButtonReturn?): remote.confirm(request)
                case (.pairing(let request), _): remote.reject(request)
                case (.problem, _): remote.dropFallbackAlert(alert)
                }
                self?.alertEnded(alert.id)
            }
        }
        return { modal.dismiss() }
    }
}

/// One app-modal run of an alert that can be taken away without an answer.
private final class ModalAlert {
    private let panel: NSAlert
    private var isDismissed = false
    private var isRunning = false

    init(panel: NSAlert) {
        self.panel = panel
    }

    /// The user's answer, or `nil` if the alert was dismissed.
    func run() -> NSApplication.ModalResponse? {
        guard !isDismissed else { return nil }
        if !NSApp.isActive {
            // The alert waits behind the other apps; the Dock icon points to it.
            NSApp.requestUserAttention(.informationalRequest)
        }
        isRunning = true
        let response = panel.runModal()
        isRunning = false
        return isDismissed ? nil : response
    }

    func dismiss() {
        guard !isDismissed else { return }
        isDismissed = true
        // Only this alert: another modal session on top stays, and the alert under it then
        // waits for a click whose answer is ignored.
        if isRunning, NSApp.modalWindow === panel.window {
            NSApp.abortModal()
        }
    }
}
#endif
