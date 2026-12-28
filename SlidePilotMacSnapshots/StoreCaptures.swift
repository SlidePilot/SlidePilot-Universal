// StoreDemoScene exists in debug builds only, like every store capture path (STORE-03).
#if DEBUG
import AppKit
import PDFKit
import SlidePilotCore
import SwiftUI
import Testing
@testable import SlidePilot

/// Raw Mac captures for the App Store screenshots (STORE-03): presenter, drawing and
/// navigator of the store fixture, in the language the test plan sets.
///
/// Runs only in `StoreCaptures.xctestplan`: one configuration per language, with
/// `-SlidePilotDemoClock 9:41` and `-SlidePilotStoreCaptures YES`, which enables the suite.
/// See `docs/store-screenshots.md`.
@Suite(.serialized, .enabled(if: UserDefaults.standard.bool(forKey: "SlidePilotStoreCaptures")))
struct StoreCaptures {
    /// The language the test plan launched the app in.
    private var language: String {
        Bundle.main.preferredLocalizations.first ?? "en"
    }

    @Test func presenter() async throws {
        try await capture(.presenter)
    }

    @Test func draw() async throws {
        try await capture(.draw, layout: PresenterLayout(arrangement: .single))
    }

    @Test func navigator() async throws {
        // The grid, as in 2.1. The test runs in the app's own defaults, so put the choice back.
        let defaults = UserDefaults.standard
        let stored = defaults.string(forKey: NavigatorStyle.storageKey)
        defaults.set(NavigatorStyle.grid.rawValue, forKey: NavigatorStyle.storageKey)
        defer { defaults.set(stored, forKey: NavigatorStyle.storageKey) }
        try await capture(.navigator)
    }

    // MARK: - Helpers

    private static let windowSize = CGSize(width: 1400, height: 900)
    /// Current slide alone on the left, next slide above the notes on the right.
    private static let presenterLayout = PresenterLayout(arrangement: .tripleLeft, slots: [.next, .notes, .current])

    private func capture(_ scene: StoreDemoScene, layout: PresenterLayout = presenterLayout) async throws {
        let data = try Fixture.data("store-\(language).pdf")
        let document = try PDFFileDocument(data: data)
        let session = PresentationSession(
            data: document.data, title: "store-\(language)", info: document.info,
            layoutStore: InMemoryPresenterLayoutStore(), companionStore: nil
        )
        scene.apply(to: session, layout: layout)
        try await capture(session, name: scene.rawValue)
    }

    private func capture(_ session: PresentationSession, name: String) async throws {
        // A window with a white toolbar icon stays that way, so each attempt opens a new one.
        for attempt in 1...5 {
            let view = DocumentView(session: session)
                .environment(SessionRegistry())
                .environment(MacPresentationWindows())
                .environment(ProStore(fixedStatus: .unlocked))
            let window = StoreWindow.make(view, size: Self.windowSize, title: "store-\(language).pdf")
            defer { window.close() }
            try await Task.sleep(for: .seconds(3))
            do {
                try await WindowSnapshot.record(
                    window, name: "store-\(language)-\(name)", activeWindowButtons: true, rejectsWhiteIcons: true
                )
                return
            } catch let error as WindowSnapshot.WhiteToolbarIcons where attempt < 5 {
                print("\(language)-\(name), attempt \(attempt): \(error)")
            }
        }
    }
}

/// A document window that draws as the active window, with colored window buttons, without
/// taking the focus from the app in front.
private final class StoreWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }

    static func make(_ view: some View, size: CGSize, title: String) -> NSWindow {
        let window = StoreWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = title
        window.appearance = NSAppearance(named: .aqua)
        let hostingView = NSHostingView(rootView: view)
        hostingView.sizingOptions = []
        hostingView.sceneBridgingOptions = [.toolbars, .title]
        window.contentView = hostingView
        window.setFrame(CGRect(origin: .zero, size: size), display: false)
        window.center()
        window.orderFront(nil)
        return window
    }
}
#endif
