#if os(iOS)
import SlidePilotCore
import SwiftUI
import UIKit

/// The launch screen's two actions. Without Pro: Unlock Pro (PRO-05) and Control Another
/// Device… (REM-07); with Pro: Control Another Device… and Settings (SET-01, #262). A third
/// action would make the system fold the actions into a More menu.
///
/// SwiftUI's launch scene drops an action without a symbol and folds even two of its actions
/// into the More menu, so both slots are set here through UIKit.
struct LaunchScreenActions: View {
    /// Passed in, not read from the environment: the sheets below are hosted from UIKit
    /// and need all of them (AppServices).
    let services: AppServices

    var body: some View {
        // The launch scene cannot present SwiftUI sheets, so all of them come from UIKit.
        LaunchActionsInstaller(slots: LaunchActionSlots(status: services.pro.status)) { [services] action in
            switch action {
            case .unlockPro:
                LaunchScreenPresenter.present(.formSheet, holdsQuestions: true, services: services) { close in
                    ProOfferView(reason: nil, close: close)
                }
            case .controlAnotherDevice:
                RemoteControlPresenter.present(services: services)
            case .settings:
                LaunchScreenPresenter.present(.formSheet, holdsQuestions: false, services: services) { _ in SettingsView() }
            }
        }
    }
}

private enum LaunchAction: String {
    case unlockPro, controlAnotherDevice, settings

    var identifier: UIAction.Identifier { UIAction.Identifier("SlidePilot.launch.\(rawValue)") }

    func uiAction(perform: @escaping (LaunchAction) -> Void) -> UIAction {
        switch self {
        case .unlockPro:
            UIAction(title: String(localized: "Unlock Pro"), identifier: identifier) { _ in perform(self) }
        case .controlAnotherDevice:
            UIAction(title: String(localized: "Control Another Device…"), identifier: identifier) { _ in perform(self) }
        case .settings:
            UIAction(
                // The launch screen's buttons put no space between symbol and title; an
                // en space gives the gear room without changing the button's height.
                title: "\u{2002}" + String(localized: "Settings"),
                image: UIImage(systemName: "gearshape"),
                identifier: identifier
            ) { _ in perform(self) }
        }
    }
}

private struct LaunchActionSlots: Equatable {
    let primary: LaunchAction
    let secondary: LaunchAction?

    init(status: ProStatus) {
        if status.showsTrialHint {
            (primary, secondary) = (.unlockPro, .controlAnotherDevice)
        } else if status.unlocksEverything {
            (primary, secondary) = (.controlAnotherDevice, .settings)
        } else {
            // Not known yet, right after launch. The primary slot must never stay empty:
            // SwiftUI fills it with Create Document.
            (primary, secondary) = (.controlAnotherDevice, nil)
        }
    }
}

private struct LaunchActionsInstaller: UIViewRepresentable {
    let slots: LaunchActionSlots
    let perform: (LaunchAction) -> Void

    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView(slots: slots, perform: perform)
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: InstallerView, context: Context) {
        view.perform = perform
        view.slots = slots
    }

    final class InstallerView: UIView {
        var perform: (LaunchAction) -> Void
        var slots: LaunchActionSlots {
            didSet { if slots != oldValue { install() } }
        }
        private var observations: [NSKeyValueObservation] = []
        private weak var observedOptions: UIDocumentViewController.LaunchOptions?
        private var isInstalling = false

        init(slots: LaunchActionSlots, perform: @escaping (LaunchAction) -> Void) {
            self.slots = slots
            self.perform = perform
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("Not created from a storyboard")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                observations = []
                observedOptions = nil
            }
            install()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            install()
        }

        /// Changes only the slots that hold another action, so correcting a slot ends here.
        private func install() {
            // Two installers with different slots (SwiftUI replacing the view) must not
            // correct each other without end.
            guard !isInstalling, window != nil, let documentController else { return }
            isInstalling = true
            defer { isInstalling = false }
            let options = documentController.launchOptions
            if options !== observedOptions { observe(options, of: documentController) }
            if options.primaryAction?.identifier != slots.primary.identifier {
                options.primaryAction = slots.primary.uiAction(perform: perform)
            }
            if options.secondaryAction?.identifier != slots.secondary?.identifier {
                options.secondaryAction = slots.secondary?.uiAction(perform: perform)
            }
        }

        /// SwiftUI sets the launch actions again whenever it updates the launch screen (e.g. for
        /// a new size class) and then puts Create Document into the primary slot, although the
        /// app only views documents. No layout pass of this view has to follow, so the slots
        /// themselves are observed and corrected at once. UIKit does not document them as
        /// observable; without it, the next layout pass still corrects them.
        private func observe(_ options: UIDocumentViewController.LaunchOptions, of controller: UIDocumentViewController) {
            observedOptions = options
            // assumeIsolated: the observers run synchronously in the setters, which UIKit
            // isolates to the main actor.
            observations = [
                controller.observe(\.launchOptions) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.install() }
                },
                options.observe(\.primaryAction) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.install() }
                },
                options.observe(\.secondaryAction) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.install() }
                },
            ]
        }

        /// The launch screen belongs to the document view controller up the responder chain.
        private var documentController: UIDocumentViewController? {
            var responder = next
            while let current = responder, !(current is UIDocumentViewController) { responder = current.next }
            return responder as? UIDocumentViewController
        }
    }
}

/// Shows the system grabber on the launch screen's document browser sheet (#262). Without it
/// the expanded browser gives no sign that it can be dragged back down. The browser is a
/// system view, so the app cannot add a close button to it; the grabber is the sheet's own.
struct LaunchBrowserGrabber: UIViewRepresentable {
    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: InstallerView, context: Context) {}

    final class InstallerView: UIView {
        private var retry: Task<Void, Never>?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            retry?.cancel()
            guard window != nil else { return }
            // The browser is presented a moment after the launch screen appears.
            retry = Task { [weak self] in
                for _ in 0..<20 {
                    if self?.showGrabber() ?? true { return }
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // The system may set up the browser's sheet again, e.g. after a size change.
            showGrabber()
        }

        /// Returns whether the browser's sheet shows the grabber.
        @discardableResult
        private func showGrabber() -> Bool {
            guard window != nil else { return false }
            // The launch screen belongs to the document view controller up the responder chain.
            var responder = next
            while let current = responder, !(current is UIDocumentViewController) { responder = current.next }
            guard let documentController = responder as? UIDocumentViewController else { return false }
            let browser = documentController.launchOptions.browserViewController
            // Before it is presented, asking for the sheet would set up one of our own.
            guard browser.presentingViewController != nil,
                  let sheet = browser.sheetPresentationController
            else { return false }
            if !sheet.prefersGrabberVisible {
                sheet.animateChanges { sheet.prefersGrabberVisible = true }
            }
            return true
        }
    }
}
#endif
