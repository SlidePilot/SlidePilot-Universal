import SlidePilotCore
import SwiftUI
#if os(iOS)
import TipKit
#endif

extension View {
    /// A double tap on the presenter's current slide does what the Curtain button does: it
    /// turns the chosen curtain or the freeze on or off (CUR-06). iPad and iPhone only; off
    /// in draw mode, where taps draw. Links keep their own single tap.
    func curtainDoubleTap(_ session: PresentationSession) -> some View {
        #if os(iOS)
        onTapGesture(count: 2) {
            guard !session.drawing.isActive else { return }
            session.curtainState.toggle()
            CurtainDoubleTapTip().invalidate(reason: .actionPerformed)
        }
        #else
        self
        #endif
    }

    /// The tip that tells about the double tap, at the Curtain button (CUR-06). It shows
    /// once the curtain or the freeze was first turned on, in any way.
    func curtainDoubleTapTip(_ session: PresentationSession) -> some View {
        #if os(iOS)
        popoverTip(CurtainDoubleTapTip())
            .onChange(of: session.curtainState.isOn) { _, isOn in
                if isOn { CurtainDoubleTapTip.curtainTurnedOn.sendDonation() }
            }
        #else
        self
        #endif
    }
}

#if os(iOS)
/// Shown once, after the curtain or the freeze was first turned on: the double tap does the
/// same from the slide (CUR-06). Gone once the double tap was used.
struct CurtainDoubleTapTip: Tip {
    /// The curtain or the freeze was turned on.
    static let curtainTurnedOn = Tips.Event(id: "curtainTurnedOn")

    var title: Text {
        Text("Double-Tap the Slide")
    }

    var message: Text? {
        Text("Double-tap your current slide to turn the curtain on or off. This menu chooses black, white or freeze.")
    }

    var image: Image? {
        Image(systemName: "curtains.closed")
    }

    var rules: [Rule] {
        #Rule(Self.curtainTurnedOn) { $0.donations.count >= 1 }
    }
}
#endif
