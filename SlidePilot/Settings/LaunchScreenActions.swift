#if os(iOS)
import SlidePilotCore
import SwiftUI
import UIKit

/// The launch screen's actions: Control Another Device… (REM-07) and, only with Pro,
/// Settings (SET-01, #262). Without Pro the launch screen has Unlock Pro and Control Another
/// Device…; a third action would make the system fold the actions into a More menu.
///
/// SwiftUI's launch scene drops an action without a symbol and folds even two of its actions
/// into the More menu, so both slots are set here through UIKit: with Pro, Control Another
/// Device… is the primary action and Settings the secondary one; without Pro, Control Another
/// Device… is the secondary action below Unlock Pro (LaunchPrimaryAction).
struct LaunchScreenActions: View {
    /// Passed in, not read from the environment: the sheets below are hosted from UIKit
    /// and need all of them (AppServices).
    let services: AppServices

    var body: some View {
        LaunchActionsInstaller(
            showsSettings: services.pro.status.unlocksEverything,
            controlAnotherDevice: { [services] in
                RemoteControlPresenter.present(services: services)
            },
            showSettings: { [services] in
                // The launch scene cannot present a SwiftUI sheet, so the settings sheet is
                // presented from UIKit, like remote mode and the Pro offer.
                LaunchScreenPresenter.present(.formSheet, holdsQuestions: false, services: services) { _ in SettingsView() }
            }
        )
    }
}

private struct LaunchActionsInstaller: UIViewRepresentable {
    let showsSettings: Bool
    let controlAnotherDevice: () -> Void
    let showSettings: () -> Void

    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: InstallerView, context: Context) {
        view.controlAnotherDevice = controlAnotherDevice
        view.showSettings = showSettings
        view.showsSettings = showsSettings
    }

    final class InstallerView: UIView {
        private static let controlIdentifier = UIAction.Identifier("SlidePilot.launchControlAnotherDevice")
        private static let settingsIdentifier = UIAction.Identifier("SlidePilot.launchSettings")

        var controlAnotherDevice: () -> Void = {}
        var showSettings: () -> Void = {}
        var showsSettings = false {
            didSet { if showsSettings != oldValue { install() } }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            install()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // SwiftUI sets the launch actions again when the size changes (e.g. on rotation).
            install(onlyIfMissing: true)
        }

        private func install(onlyIfMissing: Bool = false) {
            guard window != nil else { return }
            // The launch screen belongs to the document view controller up the responder chain.
            var responder = next
            while let current = responder, !(current is UIDocumentViewController) { responder = current.next }
            guard let documentController = responder as? UIDocumentViewController else { return }
            let options = documentController.launchOptions
            let secondaryIdentifier = showsSettings ? Self.settingsIdentifier : Self.controlIdentifier
            if onlyIfMissing, options.secondaryAction?.identifier == secondaryIdentifier { return }
            // Captures the closures, not this view, so the actions work even if SwiftUI replaces it.
            let control = UIAction(
                title: String(localized: "Control Another Device…"),
                identifier: Self.controlIdentifier
            ) { [controlAnotherDevice] _ in controlAnotherDevice() }
            if showsSettings {
                options.primaryAction = control
                options.secondaryAction = UIAction(
                    // The launch screen's buttons put no space between symbol and title; an
                    // en space gives the gear room without changing the button's height.
                    title: "\u{2002}" + String(localized: "Settings"),
                    image: UIImage(systemName: "gearshape"),
                    identifier: Self.settingsIdentifier
                ) { [showSettings] _ in showSettings() }
            } else {
                // Control Another Device… below Unlock Pro, which LaunchPrimaryAction puts
                // into the primary slot. After Pro was lost, the primary slot may still hold
                // our action.
                if options.primaryAction?.identifier == Self.controlIdentifier {
                    options.primaryAction = nil
                }
                options.secondaryAction = control
            }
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
