#if os(iOS)
import SlidePilotCore
import SwiftUI
import UIKit

/// Shows remote mode full screen over the document browser of the active window (REM-07).
/// The document launch scene only runs the action of its buttons and cannot present a
/// SwiftUI sheet, so this presents a hosting controller from UIKit.
enum RemoteControlPresenter {
    static func present(services: AppServices) {
        LaunchScreenPresenter.present(.fullScreen, services: services) { close in
            RemoteControlView(close: close)
        }
    }
}

/// Finds where the launch screen's actions can present UIKit views.
enum LaunchScreenPresenter {
    /// The top view controller of the active window.
    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        guard let scene = scenes.first(where: { $0.keyWindow?.isKeyWindow == true }) ?? scenes.first,
              var presenter = scene.keyWindow?.rootViewController
        else { return nil }
        while let presented = presenter.presentedViewController {
            presenter = presented
        }
        return presenter
    }

    /// Presents `content` over the top view controller with all app-wide objects in its
    /// environment: a view hosted from UIKit does not inherit the scene's (AppServices).
    /// `content` gets the action that dismisses it.
    static func present<Content: View>(
        _ style: UIModalPresentationStyle,
        services: AppServices,
        @ViewBuilder content: (_ close: @escaping () -> Void) -> Content
    ) {
        guard let presenter = topViewController() else { return }
        let host = UIHostingController<HostedRoot<Content>?>(rootView: nil)
        host.rootView = HostedRoot(content: content { [weak host] in host?.dismiss(animated: true) }, services: services)
        host.modalPresentationStyle = style
        presenter.present(host, animated: true)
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
