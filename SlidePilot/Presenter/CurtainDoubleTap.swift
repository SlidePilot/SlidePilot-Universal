import SlidePilotCore
import SwiftUI
#if os(iOS)
import TipKit
#endif

extension View {
    /// VoiceOver's action for the double tap on the presenter's current slide (CUR-06),
    /// which `TouchPointerGesture` recognizes together with the touch pointer: VoiceOver's
    /// own double tap activates instead. iPad and iPhone only.
    func curtainDoubleTap(_ session: PresentationSession) -> some View {
        #if os(iOS)
        accessibilityAction(named: Text("Curtain")) {
            session.curtainState.toggle()
        }
        #else
        self
        #endif
    }
}

#if os(iOS)
extension PresentationSession {
    /// A double tap on the current slide does what the Curtain button does: it turns the
    /// chosen curtain or the freeze on or off (CUR-06). The touch pointer's recognizer is off
    /// in draw mode, where taps draw.
    func toggleCurtainByDoubleTap() {
        curtainState.toggle()
        CurtainDoubleTapTip().invalidate(reason: .actionPerformed)
    }
}

/// Shown once above the slides (`externalDisplayHint(_:)`), after the curtain or the freeze
/// was first turned on: the double tap does the same from the slide (CUR-06). Gone once it
/// is closed or the double tap was used.
struct CurtainDoubleTapTip: Tip {
    /// The curtain or the freeze was turned on.
    static let curtainTurnedOn = Tips.Event(id: "curtainTurnedOn")

    var title: Text {
        Text("Double-Tap the Slide")
    }

    var message: Text? {
        Text("Double-tap your current slide to turn the curtain on or off. Touch and hold the Curtain button to choose black, white or freeze.")
    }

    var image: Image? {
        Image(systemName: "curtains.closed")
    }

    var rules: [Rule] {
        #Rule(Self.curtainTurnedOn) { $0.donations.count >= 1 }
    }
}
#endif
