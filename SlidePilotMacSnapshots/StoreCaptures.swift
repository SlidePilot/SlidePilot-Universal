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
        Bundle.main.preferredLocalizations.first.map { String($0.prefix(2)) } ?? "en"
    }

    // The presenter on slide 3: current slide large on the left, next slide and split
    // notes on the right, a 20-minute timer and the clock at 9:41.
    @Test func presenter() async throws {
        let session = try makeSession()
        try await capture(session, name: "presenter")
    }

    // Draw mode on slide 3 with two circles, current slide only.
    @Test func draw() async throws {
        let session = try makeSession(arrangement: .single)
        session.drawing.start()
        session.drawing.drawings.selectColor(.magenta)
        // Page coordinates: the slide is the left half of the store fixture's notes pages.
        let strokes = [
            Self.circle(center: RelativePoint(x: 0.182, y: 0.322), radius: (0.0354, 0.100)),
            Self.circle(center: RelativePoint(x: 0.317, y: 0.398), radius: (0.0413, 0.088)),
        ]
        session.drawing.replaceStrokes(strokes, onPage: session.currentPage)
        try await capture(session, name: "draw")
    }

    // The navigator sidebar next to the presenter, with slide 3 selected.
    @Test func navigator() async throws {
        let session = try makeSession()
        session.isNavigatorDisplayed = true
        // The grid, as in 2.1. The test runs in the app's own defaults, so put the choice back.
        let defaults = UserDefaults.standard
        let stored = defaults.string(forKey: NavigatorStyle.storageKey)
        defaults.set(NavigatorStyle.grid.rawValue, forKey: NavigatorStyle.storageKey)
        defer { defaults.set(stored, forKey: NavigatorStyle.storageKey) }
        try await capture(session, name: "navigator")
    }

    // MARK: - Helpers

    private static let windowSize = CGSize(width: 1400, height: 900)

    private func makeSession(arrangement: PresenterArrangement = .tripleLeft) throws -> PresentationSession {
        let data = try Fixture.data("store-\(language).pdf")
        let document = try PDFFileDocument(data: data)
        // Current slide alone on the left, next slide above the notes on the right.
        let layout = PresenterLayout(arrangement: arrangement, slots: [.next, .notes, .current])
        let store = InMemoryPresenterLayoutStore(layout: layout)
        let session = PresentationSession(
            data: document.data, title: "store-\(language)", info: document.info, page: 2,
            layoutStore: store, companionStore: nil
        )
        session.setNotesPosition(.right)
        session.timer.setTimer(seconds: 20 * 60)
        return session
    }

    /// A hand-drawn circle like the one the 2.1 captures used: a bit more than one turn,
    /// slightly wobbling and drifting upward.
    private static func circle(center: RelativePoint, radius: (x: Double, y: Double)) -> DrawingStroke {
        let points = (0..<80).map { i -> RelativePoint in
            let angle = -Double(i) * 2 * .pi / 72
            let wobble = 1 + 0.04 * sin(Double(i) / 72 * 2 * .pi * 1.3)
            return RelativePoint(
                x: center.x + radius.x * wobble * cos(angle),
                y: center.y + radius.y * wobble * sin(angle) - Double(i) * 0.0001
            )
        }
        return DrawingStroke(color: .magenta, points: points)
    }

    private func capture(_ session: PresentationSession, name: String) async throws {
        let view = DocumentView(session: session)
            .environment(SessionRegistry())
            .environment(MacPresentationWindows())
            .environment(ProStore(fixedStatus: .unlocked))
        let window = StoreWindow.make(view, size: Self.windowSize, title: "store-\(language).pdf")
        defer { window.close() }
        try await Task.sleep(for: .seconds(3))
        try await WindowSnapshot.record(window, name: "store-\(language)-\(name)", activeWindowButtons: true)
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
