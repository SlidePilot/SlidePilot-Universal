import SlidePilotCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

extension View {
    /// The keys of a window (NAV-01, CUR-01, CUR-04, LAY-06, REM-07): every press goes to
    /// `rules`, and `perform` does what they answer. Apply it outside every view that takes
    /// the keyboard, so the keys arrive wherever the focus is; SwiftUI offers a press here
    /// before a text view inside, and the rules leave it to the text when it types.
    func windowKeys(
        rules: @escaping () -> KeyRules,
        perform: @escaping (KeyAction) -> Bool
    ) -> some View {
        onKeyPress(phases: [.down, .repeat]) { press in
            guard let key = InputKey(press), let action = rules().action(for: key),
                  press.phase == .down || action.repeats
            else { return .ignored }
            return perform(action) ? .handled : .ignored
        }
    }

    /// The keys of a presenter or a Mac presentation window, and its part of the menu
    /// commands (`windowCommands`). Takes the keyboard when the window opens and when the
    /// notes, draw mode or the navigator's field give it back.
    /// `opensSheet` is a sheet of the window about to be presented: the window's own sheets
    /// count before the system reports them attached.
    func presenterKeys(_ session: PresentationSession, in window: InputWindow, opensSheet: Bool = false) -> some View {
        modifier(PresenterKeys(session: session, window: window, opensSheet: opensSheet))
    }

    /// The keys of the compact navigator sheet, which the presenter's keys don't reach
    /// (LAY-06, NAV-01).
    func navigatorSheetKeys(_ session: PresentationSession) -> some View {
        windowKeys(rules: { session.keyRules(in: .navigatorSheet) }, perform: session.perform)
    }
}

private struct PresenterKeys: ViewModifier {
    let session: PresentationSession
    let window: InputWindow
    let opensSheet: Bool
    @FocusState private var hasKeyboardFocus: Bool
    /// A sheet, an alert or a file panel is attached to the window.
    @State private var hasModal = false
    /// The compact navigator sheet is shown, or still on its way out: UIKit reports the
    /// presentation until its animation ends.
    @State private var hasNavigatorSheet = false

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(\.windowCommands, WindowCommands(rules: session.commandRules(in: window, hasSheet: hasSheet), session: session, drawing: session.drawingCommands))
            // Takes the keyboard when the window opens. A focused text field (the notes, the
            // navigator's field) keeps what the rules leave to it.
            .focusable()
            .focusEffectDisabled()
            .focused($hasKeyboardFocus)
            .onAppear { hasKeyboardFocus = true }
            #if os(macOS)
            // While nothing in the window has the keyboard, e.g. right after it opens, or the
            // drawing canvas has it, the window gets the keys (#120, #246).
            .background(WindowKeyboardAnchor { key, isRepeat in
                session.handleKey(key, in: window, hasSheet: hasSheet, isRepeat: isRepeat)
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
                guard !Task.isCancelled, !session.notes.isEditing, !session.drawing.isActive else { return }
                hasKeyboardFocus = true
            }
            .windowKeys(rules: { session.keyRules(in: window, hasSheet: hasSheet) }, perform: session.perform)
            .background {
                AttachedModalReader { isAttached in
                    hasModal = isAttached
                    if !isAttached { hasNavigatorSheet = false }
                }
                .accessibilityHidden(true)
            }
            .onChange(of: session.isNavigatorDisplayed && session.navigatorUsesSheet, initial: true) { _, isShown in
                if isShown { hasNavigatorSheet = true }
            }
    }

    /// The compact navigator sheet is part of the presenter: its keys keep working, and O
    /// closes it again (LAY-06).
    private var hasSheet: Bool {
        opensSheet || session.isChoosingBreakDuration || (hasModal && !hasNavigatorSheet)
    }
}

extension PresentationSession {
    /// What has the keyboard for text in `window` (`TextInput`, the one definition). The
    /// presentation window has no text of its own; the compact sheet only its field. On the
    /// Mac a hidden navigator's field never counts, even if SwiftUI still sees it focused.
    func textInput(in window: InputWindow, hasSheet: Bool) -> TextInput {
        switch window {
        case .presenter, .navigatorSheet:
            TextInput(
                hasSheet: hasSheet,
                isEditingNotes: window == .presenter && notes.isEditing,
                isFieldFocused: isNavigatorDisplayed && navigatorSearch.isFieldFocused,
                fieldText: navigatorSearch.field.text
            )
        case .presentation, .remote:
            hasSheet ? .sheet : .none
        }
    }

    func keyRules(in window: InputWindow, hasSheet: Bool = false) -> KeyRules {
        KeyRules(
            platform: .current,
            window: window,
            text: textInput(in: window, hasSheet: hasSheet),
            isBreakRunning: breakCountdown != nil,
            isDrawing: drawing.isActive,
            isNavigatorOpen: isNavigatorDisplayed,
            navigatorHoldsSearch: navigatorSearch.holdsSearch(in: self)
        )
    }

    func commandRules(in window: InputWindow, hasSheet: Bool) -> CommandRules {
        CommandRules(
            window: window == .presentation ? .presentation : .presenter,
            text: textInput(in: window, hasSheet: hasSheet),
            isDrawing: drawing.isActive
        )
    }

    /// A key that reached a view of `window` outside SwiftUI's key handling: the window
    /// itself, the drawing canvas or the navigator's field. `false` leaves it to others.
    func handleKey(_ key: InputKey, in window: InputWindow, hasSheet: Bool = false, isRepeat: Bool = false) -> Bool {
        guard let action = keyRules(in: window, hasSheet: hasSheet).action(for: key), !isRepeat || action.repeats
        else { return false }
        return perform(action)
    }

    /// Does what the key rules answer; `false` if nothing happened (no break to end).
    func perform(_ action: KeyAction) -> Bool {
        switch action {
        case let .slide(command):
            perform(command)
        case let .stepMatch(forward):
            navigatorSearch.step(forward: forward, in: self)
        case .endBreak:
            return endBreak()
        case .toggleCurtain(.black):
            curtain.toggle(.black)
        case .toggleCurtain(.white):
            curtain.toggle(.white)
        case .toggleCurtain(.freeze):
            toggleFreeze()
        case .finishDrawing:
            stopDrawing()
        case .clearSearch:
            _ = navigatorSearch.field.escape(in: NavigatorDeck(self))
        case .closeNavigator:
            isNavigatorDisplayed = false
        case .leaveRemote:
            return false
        }
        return true
    }

    /// A slide command of the keys (NAV-01, NAV-10). At 0:00 of a break the next and previous
    /// commands only end it (CUR-04).
    func perform(_ command: SlideKeyCommand) {
        switch command {
        case .previous: showPreviousPage()
        case .next: nextSlideCommand()
        case .previousFrame: showPreviousFrame()
        case .nextFrame: nextFrameCommand()
        case .first: showFirstPage()
        case .last: showLastPage()
        }
    }
}

extension InputKey {
    /// A SwiftUI key press.
    init?(_ press: KeyPress) {
        self.init(PressedKey(press.key), modifiers: KeyModifiers(press.modifiers))
    }

    #if os(macOS)
    /// An AppKit key event, for `WindowKeyboardAnchor`.
    init?(_ event: NSEvent) {
        guard let key = PressedKey(event) else { return nil }
        self.init(key, modifiers: KeyModifiers(event.modifierFlags))
    }
    #endif
}

extension PressedKey {
    init(_ key: KeyEquivalent) {
        switch key {
        case .leftArrow: self = .left
        case .rightArrow: self = .right
        case .upArrow: self = .up
        case .downArrow: self = .down
        case .pageUp: self = .pageUp
        case .pageDown: self = .pageDown
        case .space: self = .space
        case .return: self = .return
        case .home: self = .home
        case .end: self = .end
        case .escape: self = .escape
        default: self = .character(key.character)
        }
    }

    #if os(macOS)
    init?(_ event: NSEvent) {
        switch event.specialKey {
        case .leftArrow?: self = .left
        case .rightArrow?: self = .right
        case .upArrow?: self = .up
        case .downArrow?: self = .down
        case .pageUp?: self = .pageUp
        case .pageDown?: self = .pageDown
        case .home?: self = .home
        case .end?: self = .end
        case .carriageReturn?, .enter?: self = .return
        default:
            guard let character = event.charactersIgnoringModifiers?.first else { return nil }
            switch character {
            case " ": self = .space
            case "\u{1b}": self = .escape
            default: self = .character(character)
            }
        }
    }
    #endif
}

extension KeyModifiers {
    init(_ modifiers: EventModifiers) {
        self = []
        if modifiers.contains(.shift) { insert(.shift) }
        if modifiers.contains(.option) { insert(.option) }
        if modifiers.contains(.control) { insert(.control) }
        if modifiers.contains(.command) { insert(.command) }
    }

    #if os(macOS)
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.command) { insert(.command) }
    }
    #endif
}
