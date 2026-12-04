import SlidePilotCore
import Testing

@Suite struct SlideKeysTests {
    // NAV-01: Space and Return show the next slide like the clicker keys, ⇧Space the previous.
    @Test(arguments: [
        (SlideKey.right, false, SlideKeyCommand.next),
        (.down, false, .next),
        (.pageDown, false, .next),
        (.space, false, .next),
        (.return, false, .next),
        (.left, false, .previous),
        (.up, false, .previous),
        (.pageUp, false, .previous),
        (.space, true, .previous),
        (.home, false, .first),
        (.end, false, .last),
    ])
    func mapsKeys(_ key: SlideKey, shift: Bool, command: SlideKeyCommand) {
        #expect(SlideKeyCommand(key: key, shift: shift) == command)
    }

    // NAV-10: ⇧ with the arrows and page keys changes the frame.
    @Test(arguments: [
        (SlideKey.right, SlideKeyCommand.nextFrame),
        (.down, .nextFrame),
        (.pageDown, .nextFrame),
        (.left, .previousFrame),
        (.up, .previousFrame),
        (.pageUp, .previousFrame),
    ])
    func shiftChangesTheFrame(_ key: SlideKey, command: SlideKeyCommand) {
        #expect(SlideKeyCommand(key: key, shift: true) == command)
    }

    @Test(arguments: [SlideKey.return, .home, .end])
    func shiftWithOtherKeysDoesNothing(_ key: SlideKey) {
        #expect(SlideKeyCommand(key: key, shift: true) == nil)
    }

    // CUR-04: Space and Return end a break first; the other keys change the hidden slide.
    @Test func spaceAndReturnEndABreak() {
        #expect(SlideKey.allCases.filter(\.endsBreak) == [.space, .return])
    }

    // Text fields keep Space, Return, Home and End.
    @Test func textKeys() {
        #expect(SlideKey.allCases.filter(\.isTextKey) == [.space, .return, .home, .end])
    }

    // NAV-10: a field with text keeps Shift with any slide key to select text; the plain
    // arrows and page keys still change the slide.
    @Test func textFieldKeepsShiftAndTextKeys() {
        #expect(SlideKey.allCases.allSatisfy { $0.staysInTextField(shift: true) })
        #expect(SlideKey.allCases.filter { $0.staysInTextField(shift: false) } == [.space, .return, .home, .end])
    }

    // TIME-05: every next-slide key starts the time, Home, End and back do not.
    @Test func onlyNextStartsTheTime() {
        #expect(SlideKeyCommand(key: .space, shift: false)?.startsTime == true)
        #expect(SlideKeyCommand(key: .return, shift: false)?.startsTime == true)
        #expect(SlideKeyCommand(key: .right, shift: true)?.startsTime == true)
        #expect(SlideKeyCommand(key: .space, shift: true)?.startsTime == false)
        #expect(SlideKeyCommand(key: .home, shift: false)?.startsTime == false)
        #expect(SlideKeyCommand(key: .end, shift: false)?.startsTime == false)
    }
}
