/// What has the keyboard for text in a window: the one definition that the key rules and the
/// command rules read (NAV-01, NAV-10, CUR-01, LAY-06, NOTES-04, #336).
public enum TextInput: Sendable, Hashable, CaseIterable {
    /// Nothing; the window's keys and plain-letter shortcuts act.
    case none
    /// The navigator's field has the keyboard and is empty. On the Mac it has the keyboard
    /// whenever the navigator is open.
    case emptyField
    /// The navigator's field has the keyboard and holds a page number or a search.
    case fieldWithText
    /// The notes are edited (NOTES-04).
    case notes
    /// A sheet, an alert or a file panel is attached to the window. The compact navigator
    /// sheet does not count: it is part of the presenter (LAY-06).
    case sheet

    /// A sheet comes first: it has the keyboard whatever the window below holds. Then the
    /// notes, which take every key while edited, then the navigator's field.
    public init(hasSheet: Bool, isEditingNotes: Bool, isFieldFocused: Bool, fieldText: String) {
        if hasSheet {
            self = .sheet
        } else if isEditingNotes {
            self = .notes
        } else if isFieldFocused {
            self = fieldText.isEmpty ? .emptyField : .fieldWithText
        } else {
            self = .none
        }
    }

    /// Plain-letter shortcuts (and the frame shortcuts, which select text in a field) are off
    /// whenever text can be typed or a sheet is open: a typed letter never changes the
    /// presentation.
    public var blocksPlainKeys: Bool {
        self != .none
    }

    /// Whether the navigator's field has the keyboard.
    public var isField: Bool {
        self == .emptyField || self == .fieldWithText
    }
}

/// The window a key or a menu command arrives in.
public enum InputWindow: Sendable, Hashable, CaseIterable {
    /// The presenter: slides, notes, navigator sidebar, draw mode.
    case presenter
    /// The Mac presentation window after a click into it. It has no text, no navigator and no
    /// drawing canvas, and its keys never depend on the presenter's notes (NAV-01).
    case presentation
    /// The compact navigator sheet over the presenter (iPhone, narrow iPad window): the
    /// presenter's keys don't reach it (LAY-06).
    case navigatorSheet
    /// A remote window that controls another device (REM-07).
    case remote
}

/// The modifier keys held with a key.
public struct KeyModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let shift = KeyModifiers(rawValue: 1 << 0)
    public static let option = KeyModifiers(rawValue: 1 << 1)
    public static let control = KeyModifiers(rawValue: 1 << 2)
    public static let command = KeyModifiers(rawValue: 1 << 3)
}

/// A key as the platform reports it. The app maps SwiftUI's `KeyPress` and AppKit's
/// `NSEvent` to this, and `InputKey` decides what it means, once for both.
public enum PressedKey: Sendable, Hashable {
    case left, right, up, down, pageUp, pageDown, space, `return`, home, end, escape
    /// Any other key, by the characters it types without modifiers.
    case character(Character)
}

/// A key the key rules know: what clickers and keyboards send to change slides and hide the
/// screen (NAV-01, CUR-01, CUR-05).
public enum InputKey: Sendable, Hashable {
    case slide(SlideKey, shift: Bool)
    /// "." for the black curtain; clickers send it.
    case period
    case escape
    /// B, W and F. The presenter and the presentation window have menu shortcuts for them;
    /// only the remote window takes them as keys.
    case curtain(CurtainChoice)

    /// ⌘ and ⌃ combinations belong to the menus and the system (⌃⌘→, ⌘.). ⌥ belongs to text
    /// for Space, Return, Home and End; with the arrows and page keys it counts like the plain
    /// key, as before. Shift changes the slide command (NAV-10). Esc, "." and the letters
    /// count only without any modifier.
    public init?(_ key: PressedKey, modifiers: KeyModifiers) {
        if let slideKey = SlideKey(key) {
            let blocked: KeyModifiers = slideKey.isTextKey ? [.command, .control, .option] : [.command, .control]
            let shift = modifiers.contains(.shift)
            guard modifiers.isDisjoint(with: blocked), SlideKeyCommand(key: slideKey, shift: shift) != nil else { return nil }
            self = .slide(slideKey, shift: shift)
            return
        }
        guard modifiers.isEmpty else { return nil }
        switch key {
        case .escape: self = .escape
        case .character("."): self = .period
        case .character("b"): self = .curtain(.black)
        case .character("w"): self = .curtain(.white)
        case .character("f"): self = .curtain(.freeze)
        default: return nil
        }
    }
}

extension SlideKey {
    init?(_ key: PressedKey) {
        switch key {
        case .left: self = .left
        case .right: self = .right
        case .up: self = .up
        case .down: self = .down
        case .pageUp: self = .pageUp
        case .pageDown: self = .pageDown
        case .space: self = .space
        case .return: self = .return
        case .home: self = .home
        case .end: self = .end
        case .escape, .character: return nil
        }
    }
}

/// What a key does.
public enum KeyAction: Sendable, Hashable {
    /// A slide command (NAV-01, NAV-10). At 0:00 of a break it only ends the break (CUR-04),
    /// which the session decides.
    case slide(SlideKeyCommand)
    /// ↓ or ↑ highlights the next or previous match of the navigator's search (LAY-06).
    case stepMatch(forward: Bool)
    case endBreak
    /// Turns the curtain or the freeze on or off (CUR-01, CUR-05).
    case toggleCurtain(CurtainChoice)
    case finishDrawing
    /// Clears the navigator's search, as a search field does.
    case clearSearch
    case closeNavigator
    /// Goes back from the remote's slides to the presentations of the device.
    case leaveRemote

    /// Whether a held key repeats it: only moving through slides and matches. A toggle or an
    /// Esc that repeated would undo itself or go on to the next step of the Esc order.
    public var repeats: Bool {
        switch self {
        case .slide, .stepMatch: true
        default: false
        }
    }
}

/// Which key acts in which window and state (#336), for the slide keys of `SlideKey` with
/// Shift, the period, Escape and the remote's B, W and F. Every key handler of the app asks
/// this and does only what it answers; nothing else decides whether text is typed.
///
/// The rules in short:
/// - A sheet has every key except the arrows and the page keys without Shift, which still
///   change the slide like Previous and Next Slide in the menu, so a clicker keeps working.
///   The notes keep every key while edited, Esc included, which finishes editing (NOTES-04).
/// - A text field keeps the plain letters (menu shortcuts, `CommandRules`) and, while it can
///   take text, the period, Shift with every slide key (it selects, NAV-10), Space, Return,
///   Home and End. On iPad and iPhone a focused field can take text; on the Mac, where the
///   navigator's field has the keyboard whenever the navigator is open, only one with text
///   does, so an empty field leaves Space and "." to the slides (CUR-01, LAY-06).
/// - ↓ and ↑ step through the matches while the field holds a search (LAY-06, #354).
/// - Space and Return end a break before they change the slide (CUR-04).
/// - Esc ends, in this order: the break, draw mode, the search, the navigator. The Mac
///   presentation window only ends a break.
/// - The remote takes ← ↑ Page Up ⇧Space for the previous slide and → ↓ Page Down Space
///   Return for the next (⇧ with the arrows too), ".", B, W and F for the host's curtain and Esc
///   to end draw mode, then to leave; while it reconnects only Esc. Home, End and frames have no remote command.
/// - A held key repeats only slide and match steps (`KeyAction.repeats`).
public struct KeyRules: Sendable, Hashable {
    public let platform: ToolbarRules.Platform
    public let window: InputWindow
    public let text: TextInput
    public let isBreakRunning: Bool
    public let isDrawing: Bool
    public let isNavigatorOpen: Bool
    /// The navigator's field holds a search, not a page number.
    public let navigatorHoldsSearch: Bool
    /// The remote's connection; always `true` elsewhere.
    public let isConnected: Bool

    public init(
        platform: ToolbarRules.Platform,
        window: InputWindow,
        text: TextInput = .none,
        isBreakRunning: Bool = false,
        isDrawing: Bool = false,
        isNavigatorOpen: Bool = false,
        navigatorHoldsSearch: Bool = false,
        isConnected: Bool = true
    ) {
        self.platform = platform
        self.window = window
        self.isConnected = window != .remote || isConnected
        switch window {
        case .presenter:
            self.text = text
            self.isBreakRunning = isBreakRunning
            self.isDrawing = isDrawing
            // Draw mode closes the navigator (DRAW-05).
            self.isNavigatorOpen = isNavigatorOpen && !isDrawing
        case .presentation:
            // No text and no navigator: the presenter's notes and field stay in their window.
            self.text = text == .sheet ? .sheet : .none
            self.isBreakRunning = isBreakRunning
            self.isDrawing = isDrawing
            self.isNavigatorOpen = false
        case .navigatorSheet:
            // Only its field; the notes stay in the presenter below.
            self.text = text == .notes ? .none : text
            self.isBreakRunning = isBreakRunning
            self.isDrawing = false
            self.isNavigatorOpen = true
        case .remote:
            // The remote shows no break and has no navigator.
            self.text = text == .sheet ? .sheet : .none
            self.isBreakRunning = false
            self.isDrawing = isDrawing
            self.isNavigatorOpen = false
        }
        self.navigatorHoldsSearch = self.isNavigatorOpen && navigatorHoldsSearch
    }

    /// What `key` does here; `nil` leaves it to others (the field, the notes, a sheet, the
    /// menus).
    public func action(for key: InputKey) -> KeyAction? {
        if text == .sheet { return actionUnderSheet(for: key) }
        if window == .remote { return remoteAction(for: key) }
        // The notes finish editing on Esc themselves (NOTES-04).
        guard text != .notes else { return nil }
        switch key {
        case let .slide(slideKey, shift):
            return slideAction(slideKey, shift: shift)
        case .period:
            // The navigator sheet never took the period.
            guard window != .navigatorSheet, !typesText else { return nil }
            return .toggleCurtain(.black)
        case .escape:
            return escapeAction
        case .curtain:
            // The menu's shortcuts (CUR-01, CUR-05).
            return nil
        }
    }

    /// Whether the navigator's field takes typed text, so Space, Return, Home, End, Shift with
    /// the slide keys and "." stay with it.
    public var typesText: Bool {
        switch text {
        case .fieldWithText: true
        case .emptyField: platform == .touch
        case .none, .notes, .sheet: false
        }
    }

    private func slideAction(_ key: SlideKey, shift: Bool) -> KeyAction? {
        guard !(typesText && key.staysInTextField(shift: shift)),
              let command = SlideKeyCommand(key: key, shift: shift) else { return nil }
        if text.isField, navigatorHoldsSearch, !shift, key == .down || key == .up {
            return .stepMatch(forward: key == .down)
        }
        if isBreakRunning, key.endsBreak { return .endBreak }
        return .slide(command)
    }

    /// Only Previous and Next Slide, like the menu under a sheet (`CommandRules`): the arrows
    /// and the page keys without Shift. Space, Return, Home, End, Shift, ".", the letters and
    /// Esc stay with the sheet and its fields.
    private func actionUnderSheet(for key: InputKey) -> KeyAction? {
        guard isConnected, case let .slide(slideKey, shift) = key, !shift, !slideKey.isTextKey,
              let command = SlideKeyCommand(key: slideKey, shift: false) else { return nil }
        return .slide(command)
    }

    private var escapeAction: KeyAction? {
        if isBreakRunning { return .endBreak }
        guard window != .presentation else { return nil }
        if isDrawing { return .finishDrawing }
        guard isNavigatorOpen else { return nil }
        return navigatorHoldsSearch ? .clearSearch : .closeNavigator
    }

    private func remoteAction(for key: InputKey) -> KeyAction? {
        // Like the menu's slide commands, which are off while it reconnects.
        guard isConnected || key == .escape else { return nil }
        switch key {
        case let .slide(slideKey, shift):
            switch SlideKeyCommand(key: slideKey, shift: shift) {
            case .previous?, .previousFrame?: return .slide(.previous)
            case .next?, .nextFrame?: return .slide(.next)
            case .first?, .last?, nil: return nil
            }
        case .period: return .toggleCurtain(.black)
        case let .curtain(choice): return .toggleCurtain(choice)
        case .escape: return isDrawing ? .finishDrawing : .leaveRemote
        }
    }
}
