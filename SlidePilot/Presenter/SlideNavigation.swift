import SwiftUI

extension FocusedValues {
    /// The session of the focused presenter or presentation window, for the navigation commands.
    @Entry var slideNavigation: PresentationSession?
}

/// Previous Slide, Next Slide and Go Back in the Presentation menu (NAV-02, NAV-03).
/// The old app had hidden ⌃⌘←/→ items; SwiftUI cannot hide a menu item and keep its
/// shortcut, so they are visible. Plain arrows stay out of the menu: as key equivalents
/// they would win over text fields such as the notes editor.
struct SlideNavigationMenuItems: View {
    @FocusedValue(\.slideNavigation) private var session
    /// The focused remote window, which changes the slides on its host (REM-07).
    @FocusedValue(\.remoteSlideNavigation) private var remote

    var body: some View {
        Button("Previous Slide") {
            if let session { session.showPreviousPage() } else { remote?.showPreviousSlide() }
        }
            .keyboardShortcut(.leftArrow, modifiers: [.control, .command])
            // Off while draw mode blocks slide changes (NAV-04).
            .disabled(!allowsSlideChange)
        Button("Next Slide") {
            if let session { session.nextSlideCommand() } else { remote?.showNextSlide() }
        }
            .keyboardShortcut(.rightArrow, modifiers: [.control, .command])
            .disabled(!allowsSlideChange)
        Button("Go Back") { session?.goBack() }
            .keyboardShortcut("g", modifiers: .control)
            .disabled(session?.canGoBack != true)
        Divider()
        FrameMenuItems(session: session, assignsShortcuts: true)
    }

    private var allowsSlideChange: Bool {
        if let session { return session.allowsPageSwitching }
        return remote != nil
    }
}

extension PresentationSession {
    /// The presenter's own "next slide": keyboard, menu, swipe and VoiceOver's adjustable
    /// action. Only this and `nextFrameCommand()` may start the timer on the first use
    /// (NAV-09, TIME-05). Links, the navigator and the remote call `showNextPage()` or `show(page:)`
    /// directly.
    func nextSlideCommand() {
        guard !endFinishedBreak() else { return }
        // A blocked slide change does not start the timer either (NAV-04).
        guard allowsPageSwitching else { return }
        showNextPage()
        timer.nextSlideCommandWasUsed()
    }

    /// The presenter's own "next frame" (NAV-10); starts the timer like "next slide".
    func nextFrameCommand() {
        guard !endFinishedBreak() else { return }
        guard allowsPageSwitching else { return }
        showNextFrame()
        timer.nextSlideCommandWasUsed()
    }
}

extension View {
    /// Slide change with the keys of NAV-01 in a presenter or presentation window, and the
    /// session for the menu commands.
    func slideNavigationKeys(_ session: PresentationSession) -> some View {
        modifier(SlideNavigationKeys(session: session))
    }

    /// The presenter's Go Back toolbar button (NAV-03) and, on iPad, swipes to change slides (NAV-01).
    func presenterNavigation(_ session: PresentationSession) -> some View {
        modifier(PresenterNavigation(session: session))
    }
}

/// Next: → ↓ PageDown. Previous: ← ↑ PageUp. Presentation clickers send these keys.
/// With ⇧ they change the frame instead (NAV-10).
/// Space and Return are deliberately not handled, like in the old app (NAV-01).
enum SlideChangeKeys {
    static let previous: Set<KeyEquivalent> = [.leftArrow, .upArrow, .pageUp]
    static let next: Set<KeyEquivalent> = [.rightArrow, .downArrow, .pageDown]
}

/// Takes the keyboard for the presenter and changes slides with `SlideChangeKeys`.
private struct SlideNavigationKeys: ViewModifier {
    let session: PresentationSession
    @FocusState private var hasKeyboardFocus: Bool

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(\.slideNavigation, session)
            // Takes the keyboard when the window opens. A focused text field (e.g. notes)
            // keeps its own arrow keys, since only unhandled presses reach this view.
            .focusable()
            .focusEffectDisabled()
            .focused($hasKeyboardFocus)
            .onAppear { hasKeyboardFocus = true }
            #if os(macOS)
            // While nothing in the window has the keyboard, e.g. right after it opens,
            // the window takes these keys and the "." itself (#120).
            .background(WindowKeyboardAnchor { key in
                guard !session.notes.isEditing else { return false }
                switch key {
                case .previous: session.showPreviousPage()
                case .next: session.nextSlideCommand()
                case .previousFrame: session.showPreviousFrame()
                case .nextFrame: session.nextFrameCommand()
                case .period: session.curtain.toggle(.black)
                case .endBreak: return session.endBreak()
                }
                return true
            })
            #endif
            // Finishing the notes (Done, ⌘↩) gives the keys back to the slides (NOTES-04).
            .onChange(of: session.notes.isEditing) { _, isEditing in
                if !isEditing {
                    hasKeyboardFocus = true
                }
            }
            // So does leaving draw mode, whose canvas had the keyboard (DRAW-01).
            .onChange(of: session.drawing.isActive) { _, isDrawing in
                if !isDrawing {
                    hasKeyboardFocus = true
                }
            }
            // SwiftUI offers key presses to this view before an AppKit/UIKit text view
            // inside it, so they are passed on while the notes are edited (NOTES-04).
            .onKeyPress(keys: SlideChangeKeys.previous) { press in
                guard !session.notes.isEditing else { return .ignored }
                session.previousKeyWasPressed(press)
                return .handled
            }
            .onKeyPress(keys: SlideChangeKeys.next) { press in
                guard !session.notes.isEditing else { return .ignored }
                session.nextKeyWasPressed(press)
                return .handled
            }
    }
}

private extension PresentationSession {
    func previousKeyWasPressed(_ press: KeyPress) {
        if press.modifiers.contains(.shift) { showPreviousFrame() } else { showPreviousPage() }
    }

    func nextKeyWasPressed(_ press: KeyPress) {
        if press.modifiers.contains(.shift) { nextFrameCommand() } else { nextSlideCommand() }
    }
}

extension View {
    /// Only the slide-change keys, without taking the keyboard: for a view presented over the
    /// presenter (the compact navigator sheet), where the presenter's own keys don't arrive.
    func slideChangeKeys(_ session: PresentationSession) -> some View {
        modifier(SlideChangeKeysModifier(session: session))
    }
}

private struct SlideChangeKeysModifier: ViewModifier {
    let session: PresentationSession
    @FocusedValue(\.isEditingText) private var isEditingText

    func body(content: Content) -> some View {
        content
            .onKeyPress(keys: SlideChangeKeys.previous) { press in
                guard !selectsText(press) else { return .ignored }
                session.previousKeyWasPressed(press)
                return .handled
            }
            .onKeyPress(keys: SlideChangeKeys.next) { press in
                guard !selectsText(press) else { return .ignored }
                session.nextKeyWasPressed(press)
                return .handled
            }
    }

    /// Shift and the arrows select text in the page field.
    private func selectsText(_ press: KeyPress) -> Bool {
        press.modifiers.contains(.shift) && isEditingText == true
    }
}

/// The toolbar's back button (NAV-03), in `PresenterToolbar`.
struct GoBackButton: View {
    let session: PresentationSession

    var body: some View {
        Button("Go Back", systemImage: "arrow.uturn.backward.circle") {
            session.goBack()
        }
        .help(Text("Go back to the previously viewed slide"))
        .disabled(!session.canGoBack)
    }
}

private struct PresenterNavigation: ViewModifier {
    let session: PresentationSession

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .contentShape(.rect)
            // Off while the notes are edited, so dragging in the text never changes slides.
            // In draw mode the canvas keeps its own touches, so a swipe changes slides only
            // outside it (NAV-04, #297).
            .gesture(swipe, isEnabled: !session.notes.isEditing)
            #endif
    }

    #if os(iOS)
    /// A horizontal swipe changes the slide like turning a page: left shows the next slide.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 40)
            .onEnded { value in
                let distance = value.translation
                guard abs(distance.width) > abs(distance.height) else { return }
                if distance.width < 0 {
                    // Starts the time like the key: a phone usually has no keyboard (TIME-05).
                    session.nextSlideCommand()
                } else {
                    session.showPreviousPage()
                }
            }
    }
    #endif
}
