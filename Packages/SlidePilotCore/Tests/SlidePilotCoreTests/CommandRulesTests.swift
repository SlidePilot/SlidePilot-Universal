import SlidePilotCore
import Testing

@Suite struct CommandRulesTests {
    typealias Command = CommandRules.Command

    static func enabled(_ rules: CommandRules) -> Set<Command> {
        Set(Command.allCases.filter(rules.isEnabled))
    }

    static let all = Set(Command.allCases)
    static let textShortcuts: Set<Command> = [.frame, .curtain, .showPointer, .draw, .startStopTime, .resetTime, .setTimer, .showNavigator, .slotToggles]
    static let drawModeLock: Set<Command> = [.showNavigator, .searchSlides, .stepMatches, .arrangement, .slotToggles, .notesChoice, .notesSize]

    // MARK: - The matrix

    @Test func presenter() {
        // Nothing focused: everything but the drawing tools and the Format menu.
        #expect(Self.enabled(CommandRules(window: .presenter)) == Self.all.subtracting([.drawingTools, .notesFormatting]))
        // The navigator's field, empty or not: the plain letters and ⇧←/→ are off (LAY-06, NAV-10).
        for text in [TextInput.emptyField, .fieldWithText] {
            #expect(Self.enabled(CommandRules(window: .presenter, text: text))
                == Self.all.subtracting(Self.textShortcuts).subtracting([.drawingTools, .notesFormatting]))
        }
        // Notes edited: the Format menu too (NOTES-04).
        #expect(Self.enabled(CommandRules(window: .presenter, text: .notes))
            == Self.all.subtracting(Self.textShortcuts).subtracting([.drawingTools]))
        // Draw mode (DRAW-05).
        #expect(Self.enabled(CommandRules(window: .presenter, isDrawing: true))
            == Self.all.subtracting(Self.drawModeLock).subtracting([.notesFormatting]))
        // A sheet: only the slide and the zoom (decided in the review of #336).
        #expect(Self.enabled(CommandRules(window: .presenter, text: .sheet, isDrawing: true))
            == [.previousSlide, .nextSlide, .firstLastSlide, .goBack, .zoom])
    }

    // TIME-03, CUR-04, LAY-06: the sheets and the sidebar belong to the presenter. Its notes
    // and field do not reach the presentation window (NAV-01, #335).
    @Test(arguments: TextInput.allCases.filter { $0 != .sheet })
    func presentation(presenterText: TextInput) {
        let rules = CommandRules(window: .presentation, text: presenterText)
        #expect(Self.enabled(rules) == Self.all.subtracting([
            .setTimer, .customBreak, .showNavigator, .searchSlides, .stepMatches, .notesFormatting, .drawingTools,
        ]))
        #expect(!rules.notesHaveSizeKeys)
        // A, P and N stay on while the presentation is key, except in draw mode (LAY-02, DRAW-05).
        #expect(!CommandRules(window: .presentation, isDrawing: true).isEnabled(.slotToggles))
        #expect(CommandRules(window: .presentation, isDrawing: true).isEnabled(.drawingTools))
    }

    // NAV-02: First and Last Slide follow Previous and Next Slide in the presenter and the
    // presentation window, also while the notes are edited and in draw mode (#365).
    @Test(arguments: allRules.filter { $0.window != .remote })
    func firstLastSlideLikePreviousNext(_ rules: CommandRules) {
        #expect(rules.isEnabled(.firstLastSlide) == rules.isEnabled(.nextSlide))
        #expect(rules.isEnabled(.firstLastSlide))
    }

    // REM-07, TIME-09: slides, zoom, time and layout; reconnecting keeps only the layout.
    // The remote protocol has no first or last slide message (NAV-02).
    @Test func remote() {
        let withoutDrawing: Set<Command> = [
            .previousSlide, .nextSlide, .zoom, .startStopTime, .resetTime, .setTimer, .turnOffTimer, .arrangement, .slotToggles,
        ]
        #expect(Self.enabled(CommandRules(window: .remote, text: .notes)) == withoutDrawing.union([.draw]))
        // A host older than 2.3 sends no drawing (REM-08).
        #expect(Self.enabled(CommandRules(window: .remote, isDrawing: true, hasDrawing: false)) == withoutDrawing)
        // Draw mode locks the layout, like in the presenter (DRAW-05).
        #expect(Self.enabled(CommandRules(window: .remote, isDrawing: true))
            == withoutDrawing.subtracting([.arrangement, .slotToggles]).union([.draw, .drawingTools]))
        #expect(Self.enabled(CommandRules(window: .remote, isDrawing: true, isConnected: false)) == [.arrangement, .slotToggles])
        // Its Set Timer sheet: only the slides and the zoom.
        #expect(Self.enabled(CommandRules(window: .remote, text: .sheet)) == [.previousSlide, .nextSlide, .zoom])
    }

    // MARK: - Every combination

    static let allRules: [CommandRules] = CommandRules.Window.allCases.flatMap { window in
        TextInput.allCases.flatMap { text in
            [false, true].flatMap { drawing in
                [false, true].map { connected in
                    CommandRules(window: window, text: text, isDrawing: drawing, isConnected: connected)
                }
            }
        }
    }

    // No plain-letter shortcut fires while text can be typed or a sheet is open (#335).
    @Test(arguments: allRules.filter(\.text.blocksPlainKeys))
    func plainLettersOffWhileTyping(_ rules: CommandRules) {
        #expect(Self.enabled(rules).isDisjoint(with: Self.textShortcuts))
    }

    // DRAW-05: draw mode locks the navigator, the layout and the notes.
    @Test(arguments: allRules.filter(\.isDrawing))
    func drawModeLocks(_ rules: CommandRules) {
        #expect(Self.enabled(rules).isDisjoint(with: Self.drawModeLock))
    }

    // Previous and Next Slide stay on under a sheet; nothing opens another sheet or changes
    // what lies under it (decided in the review of #336).
    @Test(arguments: allRules.filter { $0.text == .sheet })
    func sheetLeavesSlidesAndZoom(_ rules: CommandRules) {
        #expect(Self.enabled(rules).isSubset(of: [.previousSlide, .nextSlide, .firstLastSlide, .goBack, .zoom]))
        #expect(rules.isEnabled(.nextSlide) == rules.isConnected)
    }

    // NOTES-05: ⌘+ and ⌘- belong to the notes only while they are edited.
    @Test(arguments: allRules)
    func sizeKeys(_ rules: CommandRules) {
        #expect(rules.notesHaveSizeKeys == (rules.text == .notes))
        #expect(rules.isEnabled(.notesFormatting) == (rules.text == .notes))
    }
}
