import SlidePilotCore
import SwiftUI

/// Black Screen (B), White Screen (W) and Freeze Screen (F) in the Presentation menu (CUR-01,
/// CUR-05). The old app's
/// hidden "." alternate for the black screen is a key press of the presenter and the
/// presentation, see `blackCurtainKey(_:)`.
struct CurtainMenuItems: View {
    @FocusedValue(\.slideNavigation) private var session
    // `nil` while the Set Timer sheet is open, so typing B or W there does not toggle the
    // curtain (the same rule as the timer's plain-letter shortcuts).
    @FocusedValue(\.presenterTimer) private var timer

    var body: some View {
        let session = timer == nil ? nil : session
        CurtainToggle(curtain: .black, session: session)
            .plainKeyShortcut("b")
        CurtainToggle(curtain: .white, session: session)
            .plainKeyShortcut("w")
        // Plain F; ⌘F stays Search Slides (CUR-05).
        FreezeToggle(session: session)
            .plainKeyShortcut("f")
    }
}

/// Freeze Screen: the audience keeps seeing the slide shown now (CUR-05).
struct FreezeToggle: View {
    let session: PresentationSession?

    var body: some View {
        let isFrozen = session?.curtainState.isFrozen == true
        Toggle(isOn: Binding { isFrozen } set: { session?.curtainState.isFrozen = $0 }) {
            Label("Freeze Screen", systemImage: HiddenScreenWarning.freezeSymbol)
        }
        .disabled(session == nil)
    }
}

/// A checkable menu item or toolbar button that shows or hides one curtain color.
struct CurtainToggle: View {
    let curtain: Curtain
    let session: PresentationSession?

    var body: some View {
        // Read here, not only in the binding, so the view observes the curtain.
        let isShown = session?.curtain == curtain
        Toggle(isOn: Binding { isShown } set: { session?.curtain.set(curtain, shown: $0) }) {
            switch curtain {
            case .white:
                Label("White Screen", systemImage: "rectangle")
            default:
                Label("Black Screen", systemImage: "rectangle.fill")
            }
        }
        .disabled(session == nil)
    }
}
