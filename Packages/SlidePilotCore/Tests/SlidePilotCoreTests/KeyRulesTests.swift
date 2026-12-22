import SlidePilotCore
import Testing

@Suite struct KeyRulesTests {
    // MARK: - Mapping

    @Test func mapsPlainKeys() {
        #expect(InputKey(.right, modifiers: []) == .slide(.right, shift: false))
        #expect(InputKey(.space, modifiers: .shift) == .slide(.space, shift: true))
        #expect(InputKey(.pageDown, modifiers: .shift) == .slide(.pageDown, shift: true))
        #expect(InputKey(.escape, modifiers: []) == .escape)
        #expect(InputKey(.character("."), modifiers: []) == .period)
        #expect(InputKey(.character("b"), modifiers: []) == .curtain(.black))
        #expect(InputKey(.character("w"), modifiers: []) == .curtain(.white))
        #expect(InputKey(.character("f"), modifiers: []) == .curtain(.freeze))
        #expect(InputKey(.character("x"), modifiers: []) == nil)
    }

    // ⌃⌘→ and ⌘. belong to the menus and the system; ⌥ to text for the text keys.
    @Test func leavesCombinationsToMenusAndText() {
        for key in [PressedKey.left, .right, .up, .down, .pageUp, .pageDown, .space, .return, .home, .end] {
            #expect(InputKey(key, modifiers: .command) == nil)
            #expect(InputKey(key, modifiers: .control) == nil)
            #expect(InputKey(key, modifiers: [.control, .command]) == nil)
        }
        #expect(InputKey(.right, modifiers: .option) == .slide(.right, shift: false))
        #expect(InputKey(.left, modifiers: [.option, .shift]) == .slide(.left, shift: true))
        for key in [PressedKey.space, .return, .home, .end] {
            #expect(InputKey(key, modifiers: .option) == nil)
        }
        for key in [PressedKey.escape, .character("."), .character("b"), .character("f")] {
            for modifiers in [KeyModifiers.shift, .option, .control, .command] {
                #expect(InputKey(key, modifiers: modifiers) == nil)
            }
        }
    }

    // ⇧Return, ⇧Home and ⇧End are no slide command: they stay unhandled everywhere.
    @Test func dropsShiftWithoutCommand() {
        #expect(InputKey(.return, modifiers: .shift) == nil)
        #expect(InputKey(.home, modifiers: .shift) == nil)
        #expect(InputKey(.end, modifiers: .shift) == nil)
    }

    // MARK: - The matrix

    /// The keys of a row of the matrix.
    static let keys: [InputKey] = [
        .slide(.right, shift: false), .slide(.down, shift: false), .slide(.up, shift: false),
        .slide(.right, shift: true), .slide(.space, shift: false), .slide(.space, shift: true),
        .slide(.return, shift: false), .slide(.home, shift: false), .period, .escape, .curtain(.freeze),
    ]

    /// What the keys of `keys` do, in that order.
    static func row(_ rules: KeyRules) -> [KeyAction?] {
        keys.map(rules.action(for:))
    }

    static let next = KeyAction.slide(.next)
    static let previous = KeyAction.slide(.previous)
    static let nextFrame = KeyAction.slide(.nextFrame)
    static let first = KeyAction.slide(.first)
    static let black = KeyAction.toggleCurtain(.black)

    // Columns: →, ↓, ↑, ⇧→, Space, ⇧Space, Return, Home, ".", Esc, F.
    @Test(arguments: ToolbarRules.Platform.allCases)
    func presenter(platform: ToolbarRules.Platform) {
        let isMac = platform == .mac
        func rules(
            _ text: TextInput = .none, breakRunning: Bool = false, drawing: Bool = false,
            navigator: Bool = false, search: Bool = false
        ) -> KeyRules {
            KeyRules(
                platform: platform, window: .presenter, text: text, isBreakRunning: breakRunning,
                isDrawing: drawing, isNavigatorOpen: navigator, navigatorHoldsSearch: search
            )
        }
        // Nothing focused: every key acts; F is the menu's.
        #expect(Self.row(rules()) == [Self.next, Self.next, Self.previous, Self.nextFrame, Self.next, Self.previous, Self.next, Self.first, Self.black, nil, nil])
        // Notes edited: the notes have every key (NOTES-04).
        #expect(Self.row(rules(.notes)) == Array(repeating: nil, count: Self.keys.count))
        // A sheet has every key but the slide steps of the arrows and page keys.
        #expect(Self.row(rules(.sheet, breakRunning: true, navigator: true, search: true)) == [Self.next, Self.next, Self.previous, nil, nil, nil, nil, nil, nil, nil, nil])
        // Draw mode: slides change (NAV-04), Esc ends draw mode.
        #expect(Self.row(rules(drawing: true)) == [Self.next, Self.next, Self.previous, Self.nextFrame, Self.next, Self.previous, Self.next, Self.first, Self.black, .finishDrawing, nil])
        // Break: Space and Return end it first (CUR-04), the arrows change the hidden slide.
        #expect(Self.row(rules(breakRunning: true)) == [Self.next, Self.next, Self.previous, Self.nextFrame, .endBreak, .endBreak, .endBreak, Self.first, Self.black, .endBreak, nil])
        // Navigator open, nothing focused (iPad sidebar): Esc closes it.
        #expect(Self.row(rules(navigator: true)) == [Self.next, Self.next, Self.previous, Self.nextFrame, Self.next, Self.previous, Self.next, Self.first, Self.black, .closeNavigator, nil])
        // Empty field: the Mac leaves Space, Shift and "." to the slides (CUR-01, LAY-06);
        // on iPad and iPhone the focused field types them.
        #expect(Self.row(rules(.emptyField, navigator: true)) == (isMac
            ? [Self.next, Self.next, Self.previous, Self.nextFrame, Self.next, Self.previous, Self.next, Self.first, Self.black, .closeNavigator, nil]
            : [Self.next, Self.next, Self.previous, nil, nil, nil, nil, nil, nil, .closeNavigator, nil]))
        // A page number in the field: it keeps the text keys, Shift and "." (NAV-10).
        #expect(Self.row(rules(.fieldWithText, navigator: true)) == [Self.next, Self.next, Self.previous, nil, nil, nil, nil, nil, nil, .closeNavigator, nil])
        // A search: ↓ and ↑ step through the matches (#354), Esc clears it first.
        #expect(Self.row(rules(.fieldWithText, navigator: true, search: true)) == [Self.next, .stepMatch(forward: true), .stepMatch(forward: false), nil, nil, nil, nil, nil, nil, .clearSearch, nil])
        // A search, but the keyboard is with the slides: the arrows change the slide.
        #expect(Self.row(rules(navigator: true, search: true)) == [Self.next, Self.next, Self.previous, Self.nextFrame, Self.next, Self.previous, Self.next, Self.first, Self.black, .clearSearch, nil])
        // Break while typing a search: Esc ends the break first, Return stays in the field.
        #expect(Self.row(rules(.fieldWithText, breakRunning: true, navigator: true, search: true)) == [Self.next, .stepMatch(forward: true), .stepMatch(forward: false), nil, nil, nil, nil, nil, nil, .endBreak, nil])
    }

    // The presentation window has no text and no navigator; its keys never depend on the
    // presenter's notes or field (NAV-01, #335).
    @Test(arguments: ToolbarRules.Platform.allCases, TextInput.allCases.filter { $0 != .sheet })
    func presentation(platform: ToolbarRules.Platform, presenterText: TextInput) {
        let rules = KeyRules(platform: platform, window: .presentation, text: presenterText, isNavigatorOpen: true, navigatorHoldsSearch: true)
        #expect(Self.row(rules) == [Self.next, Self.next, Self.previous, Self.nextFrame, Self.next, Self.previous, Self.next, Self.first, Self.black, nil, nil])
        let duringBreak = KeyRules(platform: platform, window: .presentation, text: presenterText, isBreakRunning: true, isDrawing: true)
        #expect(Self.row(duringBreak) == [Self.next, Self.next, Self.previous, Self.nextFrame, .endBreak, .endBreak, .endBreak, Self.first, Self.black, .endBreak, nil])
        // Draw mode is ended in the presenter.
        #expect(KeyRules(platform: platform, window: .presentation, isDrawing: true).action(for: .escape) == nil)
    }

    // The compact sheet takes the slide keys and Esc; its field keeps text keys and Shift.
    @Test func navigatorSheet() {
        let empty = KeyRules(platform: .touch, window: .navigatorSheet)
        #expect(Self.row(empty) == [Self.next, Self.next, Self.previous, Self.nextFrame, Self.next, Self.previous, Self.next, Self.first, nil, .closeNavigator, nil])
        let typing = KeyRules(platform: .touch, window: .navigatorSheet, text: .fieldWithText, isBreakRunning: true, navigatorHoldsSearch: true)
        #expect(Self.row(typing) == [Self.next, .stepMatch(forward: true), .stepMatch(forward: false), nil, nil, nil, nil, nil, nil, .endBreak, nil])
        // The presenter's notes below do not count.
        let notesBelow = KeyRules(platform: .touch, window: .navigatorSheet, text: .notes, isBreakRunning: true)
        #expect(notesBelow.action(for: .slide(.space, shift: false)) == .endBreak)
    }

    // REM-07: Space and Return show the next slide and ⇧Space the previous one too (decided in
    // the review of #336); Home, End and frames have no remote command.
    @Test func remote() {
        let rules = KeyRules(platform: .touch, window: .remote, text: .fieldWithText, isBreakRunning: true)
        #expect(Self.row(rules) == [Self.next, Self.next, Self.previous, Self.next, Self.next, Self.previous, Self.next, nil, Self.black, .leaveRemote, .toggleCurtain(.freeze)])
        // Esc ends draw mode first; every other key stays (REM-08).
        let drawing = KeyRules(platform: .touch, window: .remote, isDrawing: true)
        for key in Self.allKeys {
            #expect(drawing.action(for: key) == (key == .escape ? .finishDrawing : rules.action(for: key)))
        }
        #expect(rules.action(for: .slide(.pageUp, shift: false)) == Self.previous)
        #expect(rules.action(for: .slide(.end, shift: false)) == nil)
        #expect(rules.action(for: .curtain(.white)) == .toggleCurtain(.white))
        #expect(rules.action(for: .curtain(.black)) == .toggleCurtain(.black))
        // While it reconnects only Esc leaves.
        let reconnecting = KeyRules(platform: .mac, window: .remote, isConnected: false)
        #expect(Self.row(reconnecting) == [nil, nil, nil, nil, nil, nil, nil, nil, nil, .leaveRemote, nil])
        #expect(KeyRules(platform: .mac, window: .presenter, isConnected: false).isConnected)
        // Its Set Timer sheet has the keys but the slide steps.
        #expect(Self.row(KeyRules(platform: .mac, window: .remote, text: .sheet)) == [Self.next, Self.next, Self.previous, nil, nil, nil, nil, nil, nil, nil, nil])
        #expect(Self.row(KeyRules(platform: .mac, window: .remote, text: .sheet, isConnected: false)) == Array(repeating: nil, count: Self.keys.count))
    }

    // MARK: - Every combination

    static let allRules: [KeyRules] = {
        var rules: [KeyRules] = []
        for platform in ToolbarRules.Platform.allCases {
            for window in InputWindow.allCases {
                for text in TextInput.allCases {
                    for breakRunning in [false, true] {
                        for drawing in [false, true] {
                            for navigator in [false, true] {
                                for search in [false, true] {
                                    rules.append(KeyRules(
                                        platform: platform, window: window, text: text, isBreakRunning: breakRunning,
                                        isDrawing: drawing, isNavigatorOpen: navigator, navigatorHoldsSearch: search
                                    ))
                                }
                            }
                        }
                    }
                }
            }
        }
        return rules
    }()

    static let allKeys: [InputKey] = SlideKey.allCases.flatMap { [InputKey.slide($0, shift: false), .slide($0, shift: true)] }
        + [.period, .escape] + CurtainChoice.allCases.map(InputKey.curtain)

    // Under a sheet only the arrows and page keys without Shift act, as Previous and Next
    // Slide (the menu keeps these on too); the sheet has every other key.
    @Test(arguments: allRules.filter { $0.text == .sheet })
    func sheetKeepsAllButSlideSteps(_ rules: KeyRules) {
        for key in Self.allKeys {
            let expected: KeyAction? =
                if case let .slide(slideKey, false) = key, !slideKey.isTextKey {
                    SlideKeyCommand(key: slideKey, shift: false).map(KeyAction.slide)
                } else {
                    nil
                }
            #expect(rules.action(for: key) == expected)
        }
    }

    // A field that takes text keeps Space, Return, Home, End, Shift and "." (NAV-10, CUR-01).
    @Test(arguments: allRules.filter(\.typesText))
    func fieldKeepsTextKeys(_ rules: KeyRules) {
        for key in SlideKey.allCases {
            #expect(rules.action(for: .slide(key, shift: true)) == nil)
            if key.isTextKey {
                #expect(rules.action(for: .slide(key, shift: false)) == nil)
            }
        }
        #expect(rules.action(for: .period) == nil)
    }

    // Esc follows one order: the break, draw mode, the search, the navigator.
    @Test(arguments: allRules.filter { $0.window != .remote && $0.text != .notes && $0.text != .sheet })
    func escapeOrder(_ rules: KeyRules) {
        let expected: KeyAction? =
            if rules.isBreakRunning { .endBreak }
            else if rules.window == .presentation { nil }
            else if rules.isDrawing { .finishDrawing }
            else if rules.isNavigatorOpen { rules.navigatorHoldsSearch ? .clearSearch : .closeNavigator }
            else { nil }
        #expect(rules.action(for: .escape) == expected)
    }

    // Escape ends a break before draw mode on every platform (decided in the review of #336).
    @Test(arguments: ToolbarRules.Platform.allCases)
    func escapeEndsBreakBeforeDrawMode(platform: ToolbarRules.Platform) {
        let rules = KeyRules(platform: platform, window: .presenter, isBreakRunning: true, isDrawing: true)
        #expect(rules.action(for: .escape) == .endBreak)
    }

    // B, W and F are keys of the remote only; the presenter has menu shortcuts.
    @Test(arguments: allRules.filter { $0.window != .remote })
    func lettersAreMenuShortcuts(_ rules: KeyRules) {
        #expect(CurtainChoice.allCases.allSatisfy { rules.action(for: .curtain($0)) == nil })
    }

    // Draw mode closes the navigator, so it never takes Esc or the arrows then (DRAW-05).
    @Test func drawModeHasNoNavigator() {
        let rules = KeyRules(platform: .mac, window: .presenter, text: .fieldWithText, isDrawing: true, isNavigatorOpen: true, navigatorHoldsSearch: true)
        #expect(rules.isNavigatorOpen == false)
        #expect(rules.action(for: .slide(.down, shift: false)) == .slide(.next))
    }

    // A held key repeats slide and match steps only, never a toggle or Esc.
    @Test func onlyStepsRepeat() {
        #expect(KeyAction.slide(.next).repeats)
        #expect(KeyAction.stepMatch(forward: true).repeats)
        for action in [KeyAction.endBreak, .toggleCurtain(.black), .toggleCurtain(.freeze), .finishDrawing, .clearSearch, .closeNavigator, .leaveRemote] {
            #expect(!action.repeats)
        }
    }

    // MARK: - Text input

    @Test func textInputOrder() {
        #expect(TextInput(hasSheet: true, isEditingNotes: true, isFieldFocused: true, fieldText: "3") == .sheet)
        #expect(TextInput(hasSheet: false, isEditingNotes: true, isFieldFocused: true, fieldText: "3") == .notes)
        #expect(TextInput(hasSheet: false, isEditingNotes: false, isFieldFocused: true, fieldText: "3") == .fieldWithText)
        #expect(TextInput(hasSheet: false, isEditingNotes: false, isFieldFocused: true, fieldText: "") == .emptyField)
        #expect(TextInput(hasSheet: false, isEditingNotes: false, isFieldFocused: false, fieldText: "3") == .none)
        #expect(TextInput.allCases.filter(\.blocksPlainKeys) == [.emptyField, .fieldWithText, .notes, .sheet])
    }
}
