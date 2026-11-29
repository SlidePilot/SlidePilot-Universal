#if os(iOS)
import SlidePilotCore
import SwiftUI
import UIKit

/// The launch screen's Settings action (SET-01, #262), shown only with Pro. Without Pro the
/// launch screen already has Unlock Pro and Control Another Device…; a third action would make
/// the system fold the actions into a More menu.
///
/// SwiftUI's launch scene puts its own action into UIKit's secondary slot, and folds even two
/// of its actions into the More menu. So with Pro, both slots are set here: Control Another
/// Device… as the primary action and Settings as the secondary one.
struct LaunchSettingsActions: View {
    @Environment(AppSettings.self) private var settings
    @Environment(RemoteService.self) private var remote
    @Environment(ProStore.self) private var pro
    @Environment(OpenCompanions.self) private var companions

    var body: some View {
        LaunchActionsInstaller(
            isShown: pro.status.unlocksEverything,
            controlAnotherDevice: { [remote, settings, pro] in
                RemoteControlPresenter.present(remote: remote, settings: settings, pro: pro)
            },
            showSettings: { [settings, remote, pro, companions] in
                LaunchSettingsPresenter.present(settings: settings, remote: remote, pro: pro, companions: companions)
            }
        )
    }
}

/// The launch scene cannot present a SwiftUI sheet, so this presents the settings sheet
/// from UIKit, like remote mode and the Pro offer.
private enum LaunchSettingsPresenter {
    static func present(settings: AppSettings, remote: RemoteService, pro: ProStore, companions: OpenCompanions) {
        guard let presenter = LaunchScreenPresenter.topViewController() else { return }
        let host = UIHostingController(rootView: PresentedSettings(
            settings: settings, remote: remote, pro: pro, companions: companions
        ))
        host.modalPresentationStyle = .formSheet
        presenter.present(host, animated: true)
    }
}

private struct LaunchActionsInstaller: UIViewRepresentable {
    let isShown: Bool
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
        view.isShown = isShown
    }

    final class InstallerView: UIView {
        private static let controlIdentifier = UIAction.Identifier("SlidePilot.launchControlAnotherDevice")
        private static let settingsIdentifier = UIAction.Identifier("SlidePilot.launchSettings")
        var controlAnotherDevice: () -> Void = {}
        var showSettings: () -> Void = {}
        var isShown = false {
            didSet { if isShown != oldValue { install() } }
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
            if onlyIfMissing {
                guard isShown, options.secondaryAction?.identifier != Self.settingsIdentifier else { return }
            }
            // Captures the closures, not this view, so the actions work even if SwiftUI replaces it.
            let control = UIAction(
                title: String(localized: "Control Another Device…"),
                image: UIImage(systemName: "appletvremote.gen4"),
                identifier: Self.controlIdentifier
            ) { [controlAnotherDevice] _ in controlAnotherDevice() }
            if isShown {
                options.primaryAction = control
                options.secondaryAction = UIAction(
                    title: String(localized: "Settings"),
                    image: UIImage(systemName: "gearshape"),
                    identifier: Self.settingsIdentifier
                ) { [showSettings] _ in showSettings() }
            } else if options.secondaryAction?.identifier == Self.settingsIdentifier {
                // Pro was lost: back to Control Another Device… next to Unlock Pro, which
                // LaunchPrimaryAction puts into the primary slot.
                if options.primaryAction?.identifier == Self.controlIdentifier {
                    options.primaryAction = nil
                }
                options.secondaryAction = control
            }
        }
    }
}

private struct PresentedSettings: View {
    let settings: AppSettings
    let remote: RemoteService
    let pro: ProStore
    let companions: OpenCompanions

    var body: some View {
        SettingsView()
            .environment(settings)
            .environment(remote)
            .environment(pro)
            .environment(companions)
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
