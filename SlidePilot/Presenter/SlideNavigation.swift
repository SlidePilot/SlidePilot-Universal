import SlidePilotCore
import SwiftUI

extension FocusedValues {
    /// The session of the focused presenter or presentation window, for the navigation commands.
    @Entry var slideNavigation: PresentationSession?
}

/// Previous Slide, Next Slide, the frame commands and Go Back in the Presentation menu
/// (NAV-02, NAV-03, NAV-10).
/// The ⌃⌘←/→ items are visible, since SwiftUI cannot hide a menu item and keep its
/// shortcut. Plain arrows stay out of the menu: as key equivalents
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
        FrameMenuItems(session: session, assignsShortcuts: true)
        Button("Go Back") { session?.goBack() }
            .keyboardShortcut("g", modifiers: .control)
            .disabled(session?.canGoBack != true)
    }

    private var allowsSlideChange: Bool {
        if let session { return session.allowsPageSwitching }
        return remote != nil
    }
}

extension PresentationSession {
    /// "Next slide" of the presenter (keyboard, menu, swipe, VoiceOver's adjustable action)
    /// and of a remote controller (REM-05). Only this and `nextFrameCommand()` may start the
    /// timer on the first use (NAV-09, TIME-05). Links and the navigator call `showNextPage()`
    /// or `show(page:)` directly.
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

    /// A slide key of the presenter, the presentation or the navigator sheet (NAV-01).
    /// Space and Return end a break first, at any time (CUR-04).
    func slideKeyWasPressed(_ key: SlideKey, shift: Bool) -> Bool {
        guard let command = SlideKeyCommand(key: key, shift: shift) else { return false }
        if key.endsBreak, endBreak() { return true }
        switch command {
        case .previous: showPreviousPage()
        case .next: nextSlideCommand()
        case .previousFrame: showPreviousFrame()
        case .nextFrame: nextFrameCommand()
        case .first: showFirstPage()
        case .last: showLastPage()
        }
        return true
    }
}

extension View {
    /// Slide change with the keys of NAV-01 in a presenter or presentation window, and the
    /// session for the menu commands. `windowHasNotes` is false for the Mac presentation
    /// window, whose keys never go to the presenter's notes.
    func slideNavigationKeys(_ session: PresentationSession, windowHasNotes: Bool = true) -> some View {
        modifier(SlideNavigationKeys(session: session, windowHasNotes: windowHasNotes))
    }

    /// The presenter's Go Back toolbar button (NAV-03) and, on iPad, swipes to change slides (NAV-01).
    func presenterNavigation(_ session: PresentationSession) -> some View {
        modifier(PresenterNavigation(session: session))
    }

    /// Two-finger swipes on the presenter's current slide (iPad and iPhone): what they do
    /// is `SlideGestures.twoFingerSwipe`, the next or previous frame (NAV-10), and in draw
    /// mode, where one finger draws, the next or previous slide (NAV-01).
    @ViewBuilder
    func twoFingerSwipes(_ session: PresentationSession) -> some View {
        #if os(iOS)
        background {
            TwoFingerSwipeArea(
                // On while zoomed, where two fingers move the slide: it still marks a touch
                // with two fingers for the one-finger swipe.
                isEnabled: session.slideGestures(on: .currentSlide, isZoomed: false).twoFingerSwipe != .nothing,
                canSwipe: { session.twoFingerSwipeAction != .nothing },
                touchesHadTwoFingers: { session.touchesHadTwoFingers = $0 },
                swiped: { session.twoFingerSwipe($0) }
            )
        }
        #else
        self
        #endif
    }
}

extension PresentationSession {
    /// What a two-finger swipe on the current slide does now. The zoom is taken where a
    /// running zoom animation ends, so a swipe right after zooming out counts.
    var twoFingerSwipeAction: SlideGestures.Swipe {
        slideGestures(on: .currentSlide, isZoomed: zoom.target.isZoomed).twoFingerSwipe
    }

    /// Goes the way of a two-finger swipe through the same commands as the menu and keys,
    /// so Go Back and the timer's auto-start behave alike (NAV-03, TIME-05).
    func twoFingerSwipe(_ direction: TwoFingerSwipe.Direction) {
        switch (twoFingerSwipeAction, direction) {
        case (.changeFrame, .forward): nextFrameCommand()
        case (.changeFrame, .backward): showPreviousFrame()
        case (.changeSlide, .forward): nextSlideCommand()
        case (.changeSlide, .backward): showPreviousPage()
        case (.nothing, _): return
        }
        // The pinch that ran along may have nudged the zoom, e.g. on the last slide where
        // nothing changes; the swipe started on the whole slide (PRE-03).
        zoom.reset()
    }
}

/// The keys of `SlideKey` (NAV-01): what presentation clickers and keyboards send. The
/// commands are in `SlideKeyCommand`.
enum SlideChangeKeys {
    static let all: Set<KeyEquivalent> = [
        .leftArrow, .rightArrow, .upArrow, .downArrow, .pageUp, .pageDown, .space, .return, .home, .end,
    ]

    /// The clicker keys alone, for the remote window (REM-07).
    static let previous: Set<KeyEquivalent> = [.leftArrow, .upArrow, .pageUp]
    static let next: Set<KeyEquivalent> = [.rightArrow, .downArrow, .pageDown]

    static func slideKey(_ key: KeyEquivalent) -> SlideKey? {
        switch key {
        case .leftArrow: .left
        case .rightArrow: .right
        case .upArrow: .up
        case .downArrow: .down
        case .pageUp: .pageUp
        case .pageDown: .pageDown
        case .space: .space
        case .return: .return
        case .home: .home
        case .end: .end
        default: nil
        }
    }

    /// ⌘, ⌃ and ⌥ combinations belong to menus and text; Shift changes the command.
    static func command(for press: KeyPress) -> (key: SlideKey, shift: Bool)? {
        guard let key = slideKey(press.key) else { return nil }
        // The arrows took ⌥ before (word-wise in text, page-wise elsewhere); the new keys do not.
        let blocked: EventModifiers = key.isTextKey ? [.command, .control, .option] : [.command, .control]
        guard press.modifiers.isDisjoint(with: blocked) else { return nil }
        return (key, press.modifiers.contains(.shift))
    }
}

/// Takes the keyboard for the presenter and changes slides with `SlideChangeKeys`.
private struct SlideNavigationKeys: ViewModifier {
    let session: PresentationSession
    let windowHasNotes: Bool
    @FocusState private var hasKeyboardFocus: Bool
    @FocusedValue(\.isEditingText) private var isEditingText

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
                guard !notesHaveTheKeys else { return false }
                switch key {
                case let .slide(key, shift): return session.slideKeyWasPressed(key, shift: shift)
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
            // So does the navigator when it is done with its field: after Return on a page,
            // a chosen thumbnail or when it closes (LAY-06). On iPad and iPhone nothing would
            // have the keyboard then, and the arrow keys would not change slides. Not on any
            // lost focus: Tab from the field moves on to the next control.
            .task(id: session.navigatorSearch.keyboardHandBacks) {
                // Once the field has given it up; not when the window opens.
                guard session.navigatorSearch.keyboardHandBacks > 0 else { return }
                await Task.yield()
                guard !Task.isCancelled, !notesHaveTheKeys, !session.drawing.isActive else { return }
                hasKeyboardFocus = true
            }
            // SwiftUI offers key presses to this view before an AppKit/UIKit text view
            // inside it, so they are passed on while the notes are edited (NOTES-04).
            .onKeyPress(keys: SlideChangeKeys.all) { press in
                guard !notesHaveTheKeys, let (key, shift) = SlideChangeKeys.command(for: press),
                      !(key.staysInTextField(shift: shift) && TextFieldTyping.isTyping(isEditingText))
                else { return .ignored }
                // The notes returned above and the time sheets take their own keys, so a
                // text being edited here is the navigator's field (#354).
                if isEditingText == true, session.navigatorFieldStep(key, shift: shift) { return .handled }
                return session.slideKeyWasPressed(key, shift: shift) ? .handled : .ignored
            }
    }

    /// The notes of this window are edited. A Mac presentation window has none: the notes
    /// of its presenter keep the keyboard of their own window only (NAV-01).
    private var notesHaveTheKeys: Bool {
        windowHasNotes && session.notes.isEditing
    }
}

/// Whether text is typed in a field of the key window, such as the navigator's page field:
/// Shift with the slide keys, Space, Return, Home, End and "." stay with it (NAV-10,
/// CUR-01, LAY-06). On the Mac that field has the keyboard whenever the navigator is open,
/// so there only typed text counts. The break keys follow it too (CUR-04).
enum TextFieldTyping {
    static func isTyping(_ isEditingText: Bool?) -> Bool {
        #if os(macOS)
        // Only an editable view: the notes are read-only outside editing.
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable else { return false }
        return !editor.string.isEmpty
        #else
        isEditingText == true
        #endif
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
            .onKeyPress(keys: SlideChangeKeys.all) { press in
                // Shift and the arrows select text in the page field; Space, Return, Home
                // and End type or move in it.
                guard let (key, shift) = SlideChangeKeys.command(for: press),
                      !(isEditingText == true && key.staysInTextField(shift: shift))
                else { return .ignored }
                if isEditingText == true, session.navigatorFieldStep(key, shift: shift) { return .handled }
                return session.slideKeyWasPressed(key, shift: shift) ? .handled : .ignored
            }
    }
}

/// The toolbar's back button (NAV-03), in `PresenterToolbar`. On iPhone and iPad it is a
/// Navigation menu whose tap goes back and that also holds the frame commands (NAV-10), which
/// have no menu bar there (#302).
struct GoBackButton: View {
    let session: PresentationSession
    /// In the bar the button's tap goes back, so it shows the back symbol; in the overflow
    /// menu (iPhone, iPad) it is a submenu of its own and is named for the whole menu.
    var isInBar = true

    var body: some View {
        #if os(iOS)
        Menu {
            Button("Go Back", systemImage: Self.symbol) { session.goBack() }
                .disabled(!session.canGoBack)
            Divider()
            FrameMenuItems(session: session)
            GroupBuildStepsToggle(session: session)
        } label: {
            if isInBar {
                Label("Navigation", systemImage: Self.symbol)
            } else {
                // A submenu of the overflow menu, where the frame commands under "Go Back"
                // made no sense; the branch stands for jumping between slides and frames.
                Label("Navigation", systemImage: "arrow.trianglehead.branch")
            }
        } primaryAction: {
            session.goBack()
        }
        .help(Text("Go back to the previously viewed slide"))
        // The menu stays available when there is nothing to go back to.
        .accessibilityHint(Text("Goes back to the previously viewed slide. The menu has the frame commands."))
        // A menu cannot look disabled, so VoiceOver says when there is nothing to go back to.
        .accessibilityValue(session.canGoBack ? Text(verbatim: "") : Text("Nothing to go back to"))
        #else
        Button("Go Back", systemImage: Self.symbol) {
            session.goBack()
        }
        .help(Text("Go back to the previously viewed slide"))
        .disabled(!session.canGoBack)
        #endif
    }

    private static let symbol = "arrow.uturn.backward.circle"
}

private struct PresenterNavigation: ViewModifier {
    let session: PresentationSession

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .contentShape(.rect)
            // The window-wide swipe follows the `.otherSlots` rules: off while the notes are
            // edited, so dragging in the text never changes slides. On the current slide its
            // own recognizers (zoomed drag, touch pointer, drawing canvas) take the touch
            // first, as `SlideGestures` says for `.currentSlide` (NAV-04, #297, PRE-03).
            .gesture(swipe, isEnabled: session.slideGestures(on: .otherSlots).oneFingerDrag == .changeSlide)
            #endif
    }

    #if os(iOS)
    /// A horizontal swipe changes the slide like turning a page: left shows the next slide.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: SlideGestures.swipeDistance)
            .onEnded { value in
                guard let direction = SlideGestures.swipeDirection(dx: value.translation.width, dy: value.translation.height)
                else { return }
                // One of two fingers: the two-finger swipe decides (NAV-10).
                guard !session.touchesHadTwoFingers else { return }
                switch direction {
                // Starts the time like the key: a phone usually has no keyboard (TIME-05).
                case .forward: session.nextSlideCommand()
                case .backward: session.showPreviousPage()
                }
            }
    }
    #endif
}
