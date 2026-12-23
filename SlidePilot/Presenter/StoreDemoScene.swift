#if DEBUG
import Foundation
import SlidePilotCore

/// Debug builds only: the states of the App Store screenshots (STORE-03), set on a document
/// as it opens. The iOS captures pass `-SlidePilotDemoScene presenter|draw|navigator` and
/// `-SlidePilotDemoLayout <arrangement>:<slot>,<slot>,<slot>`; the Mac captures call
/// `apply(to:layout:)` directly. All show slide 3 of the store fixture with split notes on
/// the right and a 20-minute timer.
enum StoreDemoScene: String {
    case presenter, draw, navigator

    /// The scene and layout of the launch arguments, if any.
    static var launchArguments: (scene: StoreDemoScene, layout: PresenterLayout?)? {
        let defaults = UserDefaults.standard
        guard let scene = defaults.string(forKey: "SlidePilotDemoScene").flatMap(StoreDemoScene.init) else { return nil }
        return (scene, defaults.string(forKey: "SlidePilotDemoLayout").flatMap(layout(from:)))
    }

    /// "tripleLeft:next,notes,current" or "single".
    static func layout(from text: String) -> PresenterLayout? {
        let parts = text.split(separator: ":", maxSplits: 1)
        guard let first = parts.first, let arrangement = PresenterArrangement(rawValue: String(first)) else { return nil }
        guard parts.count == 2 else { return PresenterLayout(arrangement: arrangement) }
        let slots = parts[1].split(separator: ",").compactMap { PresenterSlot(rawValue: String($0)) }
        return PresenterLayout(arrangement: arrangement, slots: slots)
    }

    func apply(to session: PresentationSession, layout: PresenterLayout?) {
        session.showPage(2)
        session.setNotesPosition(.right)
        session.timer.setTimer(seconds: 20 * 60)
        if let layout {
            session.layout.applyStoredLayout(layout)
        }
        // The document may keep the drawings and navigator of an earlier capture.
        session.drawing.drawings.replaceStrokes([], onPage: session.currentPage)
        session.isNavigatorDisplayed = false
        switch self {
        case .presenter:
            break
        case .draw:
            session.drawing.start()
            session.drawing.drawings.selectInk(.pen(.magenta))
            // Page coordinates: the slide is the left half of the store fixture's notes pages.
            session.drawing.drawings.replaceStrokes([
                Self.circle(center: RelativePoint(x: 0.182, y: 0.322), radius: (0.0354, 0.100)),
                Self.circle(center: RelativePoint(x: 0.317, y: 0.398), radius: (0.0413, 0.088)),
            ], onPage: session.currentPage)
        case .navigator:
            session.isNavigatorDisplayed = true
        }
    }

    /// A hand-drawn circle: a bit more than one turn, slightly wobbling and drifting upward.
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
}
#endif
