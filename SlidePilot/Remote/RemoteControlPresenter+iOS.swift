#if os(iOS)
import SlidePilotCore
import SwiftUI
import UIKit

/// Shows remote mode full screen over the document browser of the active window (REM-07).
/// The document launch scene only runs the action of its buttons and cannot present a
/// SwiftUI sheet, so this presents a hosting controller from UIKit.
enum RemoteControlPresenter {
    static func present(services: AppServices) {
        LaunchScreenPresenter.present(.fullScreen, holdsQuestions: true, services: services) { close in
            RemoteControlView(close: close)
        }
    }
}

/// Finds where the launch screen's actions can present UIKit views.
enum LaunchScreenPresenter {
    /// The top view controller of the active window.
    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.filter { $0.activationState == .foregroundActive }
        return (active.first { $0.keyWindow?.isKeyWindow == true } ?? active.first).flatMap(topViewController(in:))
    }

    /// The top view controller of `scene`; `nil` while it is not active.
    static func topViewController(in scene: UIWindowScene) -> UIViewController? {
        guard scene.activationState == .foregroundActive, var presenter = scene.keyWindow?.rootViewController else { return nil }
        while let presented = presenter.presentedViewController {
            presenter = presented
        }
        return presenter
    }

    /// Presents `content` over the top view controller with all app-wide objects in its
    /// environment: a view hosted from UIKit does not inherit the scene's (AppServices).
    /// `content` gets the action that dismisses it. `holdsQuestions`: a question that comes up
    /// meanwhile (SYNC-08) waits until it is dismissed, for views that must not be covered
    /// (remote mode, a purchase); the caller decides, so a new view cannot forget it.
    static func present<Content: View>(
        _ style: UIModalPresentationStyle,
        holdsQuestions: Bool,
        services: AppServices,
        @ViewBuilder content: (_ close: @escaping () -> Void) -> Content
    ) {
        guard let presenter = topViewController() else { return }
        let host = LaunchScreenHost<Content>(holdsQuestions: holdsQuestions)
        host.rootView = HostedRoot(content: content { [weak host] in host?.dismiss(animated: true) }, services: services)
        host.modalPresentationStyle = style
        presenter.present(host, animated: true)
    }
}

/// What the launch screen presents, marked with whether questions wait for it.
@MainActor
protocol LaunchScreenHosted: UIViewController {
    var holdsQuestions: Bool { get }
}

private final class LaunchScreenHost<Content: View>: UIHostingController<HostedRoot<Content>?>, LaunchScreenHosted {
    let holdsQuestions: Bool

    init(holdsQuestions: Bool) {
        self.holdsQuestions = holdsQuestions
        super.init(rootView: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Not created from a storyboard")
    }
}

/// The root of a view hosted from UIKit, with the app's services.
struct HostedRoot<Content: View>: View {
    let content: Content
    let services: AppServices

    var body: some View {
        content.appServices(services)
    }
}
#endif
