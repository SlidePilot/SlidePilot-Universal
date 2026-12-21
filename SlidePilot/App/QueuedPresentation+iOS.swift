#if os(iOS)
import SlidePilotCore
import SwiftUI
import UIKit

extension View {
    /// Shows a sheet, an alert, a popover or a file dialog of SwiftUI through the window's
    /// presentation queue (`PresentationQueue`): right away in the usual case, and after a
    /// presentation that is still animating in otherwise. Without it SwiftUI loses the later
    /// one, and a lost sheet blocks every sheet of the window until the document is reopened.
    ///
    /// Every SwiftUI presentation on iPad and iPhone goes through this:
    ///
    ///     .queuedPresentation($isShowingSettings) { view, isPresented in
    ///         view.sheet(isPresented: isPresented) { SettingsView() }
    ///     }
    func queuedPresentation<Presented: View>(
        _ isPresented: Binding<Bool>,
        @ViewBuilder _ present: @escaping (Self, Binding<Bool>) -> Presented
    ) -> some View {
        QueuedPresentation(isRequested: isPresented, content: self, present: present)
    }
}

private struct QueuedPresentation<Content: View, Presented: View>: View {
    @Binding var isRequested: Bool
    let content: Content
    let present: (Content, Binding<Bool>) -> Presented

    /// Whether SwiftUI has the request.
    @State private var isAdmitted = false
    @State private var request = UUID()
    @State private var anchor = WindowAnchor()

    /// How often a waiting request asks again; a presentation animates in for about 0.4 s.
    private static var retryInterval: Duration { .milliseconds(20) }

    var body: some View {
        present(content, Binding(
            get: { isRequested && isAdmitted },
            set: { isRequested = $0 }
        ))
        .background {
            WindowAnchorView(anchor: anchor, request: request)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        // In the same view update as the request, so the usual case costs no time.
        .onChange(of: isRequested, initial: true) { _, isRequested in
            if isRequested {
                isAdmitted = admit()
            } else {
                isAdmitted = false
                PresentationQueues.shared.withdraw(request)
            }
        }
        .task(id: isRequested && !isAdmitted) {
            guard !isAdmitted else { return }
            while true {
                // Also after the sleep: a request withdrawn in the meantime must not be admitted.
                guard !Task.isCancelled, isRequested else { return }
                if admit() { break }
                do {
                    try await Task.sleep(for: Self.retryInterval)
                } catch {
                    return
                }
            }
            isAdmitted = true
        }
        .onDisappear {
            PresentationQueues.shared.withdraw(request)
        }
    }

    private func admit() -> Bool {
        // A view in a menu or a toolbar is in no window, and one that just appeared not yet:
        // the active window is where its presentation shows (`AnchorView` corrects a wrong
        // guess). Without any window nothing can be on its way in.
        guard let window = anchor.view?.window ?? PresentationQueues.activeWindow else { return true }
        return PresentationQueues.shared.admit(request, in: window)
    }
}

/// The presentation queues of the app's windows. One per window and not per view, because
/// the presentations of all views of a window share its view controllers. Shared by the
/// whole app, because views in menus and in hosting controllers of their own get no
/// environment of a scene; it holds nothing of a document.
@MainActor
private final class PresentationQueues {
    static let shared = PresentationQueues()

    private init() {}

    private struct Entry {
        weak var window: UIWindow?
        var queue = PresentationQueue<UUID, ObjectIdentifier>()
    }

    private var entries: [ObjectIdentifier: Entry] = [:]

    func admit(_ request: UUID, in window: UIWindow) -> Bool {
        let key = ObjectIdentifier(window)
        // Not the entry of a closed window whose address this one got.
        var entry = entries[key].flatMap { $0.window === window ? $0 : nil } ?? Entry(window: window)
        let isAdmitted = entry.queue.admit(request, window: Self.presentations(in: window), now: .now)
        entries[key] = entry
        dropIdleQueues()
        return isAdmitted
    }

    func withdraw(_ request: UUID) {
        for key in entries.keys {
            entries[key]?.queue.withdraw(request)
        }
        dropIdleQueues()
    }

    /// Moves a request that the active window admitted, because its view was not in a window
    /// yet, to the view's own window, so it holds up no request of another window.
    func settle(_ request: UUID, in window: UIWindow) {
        let own = ObjectIdentifier(window)
        var wasElsewhere = false
        for key in entries.keys where key != own {
            guard var entry = entries[key], !entry.queue.isIdle else { continue }
            entry.queue.withdraw(request)
            if entry.queue.isIdle { wasElsewhere = true }
            entries[key] = entry
        }
        dropIdleQueues()
        if wasElsewhere { _ = admit(request, in: window) }
    }

    private func dropIdleQueues() {
        entries = entries.filter { $0.value.window != nil && !$0.value.queue.isIdle }
    }

    /// The key window of the active scene; never the one on an external display, which
    /// presents nothing.
    static var activeWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.session.role == .windowApplication && $0.activationState == .foregroundActive }
        return (scenes.first { $0.keyWindow?.isKeyWindow == true } ?? scenes.first)?.keyWindow
    }

    private static func presentations(in window: UIWindow) -> PresentationQueue<UUID, ObjectIdentifier>.Presentations {
        var presentations = PresentationQueue<UUID, ObjectIdentifier>.Presentations()
        var controller = window.rootViewController?.presentedViewController
        while let presented = controller {
            presentations.presented.append(ObjectIdentifier(presented))
            if presented.isBeingPresented { presentations.isPresenting = true }
            controller = presented.presentedViewController
        }
        return presentations
    }
}

/// Holds the view that tells which window a presentation belongs to.
private final class WindowAnchor {
    weak var view: UIView?
}

private struct WindowAnchorView: UIViewRepresentable {
    let anchor: WindowAnchor
    let request: UUID

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.request = request
        anchor.view = view
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        view.request = request
        anchor.view = view
    }
}

/// Tells the queues which window the request of its view belongs to, as soon as it is in one.
private final class AnchorView: UIView {
    var request: UUID?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window, let request else { return }
        PresentationQueues.shared.settle(request, in: window)
    }
}
#endif
