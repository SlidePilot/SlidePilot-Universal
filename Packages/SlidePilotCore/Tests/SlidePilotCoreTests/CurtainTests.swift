import SlidePilotCore
import Testing

@Suite
struct CurtainTests {
    @Test func startsHidden() {
        let curtain = Curtain.none
        #expect(!curtain.isShown)
    }

    @Test func sameKeyShowsAndHides() {
        var curtain = Curtain.none
        curtain.toggle(.black)
        #expect(curtain == .black)
        #expect(curtain.isShown)
        curtain.toggle(.black)
        #expect(curtain == .none)

        curtain.toggle(.white)
        #expect(curtain == .white)
        curtain.toggle(.white)
        #expect(curtain == .none)
    }

    // Black and white are mutually exclusive: the other color replaces the shown one.
    @Test func otherColorReplacesShownCurtain() {
        var curtain = Curtain.black
        curtain.toggle(.white)
        #expect(curtain == .white)
        curtain.toggle(.black)
        #expect(curtain == .black)
    }

    @Test func setShowsAndHidesOneColor() {
        var curtain = Curtain.none
        curtain.set(.black, shown: true)
        #expect(curtain == .black)
        curtain.set(.black, shown: true)
        #expect(curtain == .black)
        curtain.set(.white, shown: true)
        #expect(curtain == .white)
        // Hiding the color that is not shown keeps the shown one.
        curtain.set(.black, shown: false)
        #expect(curtain == .white)
        curtain.set(.white, shown: false)
        #expect(curtain == .none)
    }

    @Test func toggleNoneHides() {
        var curtain = Curtain.white
        curtain.toggle(.none)
        #expect(curtain == .none)
        curtain.toggle(.none)
        #expect(curtain == .none)
    }
}

@Suite
struct CurtainStateTests {
    @Test func buttonStartsWithBlack() {
        var state = CurtainState()
        #expect(state.choice == .black)
        state.toggle()
        #expect(state.shown == .black)
        #expect(state.isOn)
        state.toggle()
        #expect(state.shown == .none)
        #expect(!state.isOn)
    }

    // Once white was shown, the button keeps showing white (CUR-01, changed 2026-11-25).
    @Test func buttonKeepsTheKindShownLast() {
        var state = CurtainState()
        state.shown = .white
        state.toggle()
        #expect(state.shown == .none)
        #expect(state.choice == .white)
        state.toggle()
        #expect(state.shown == .white)
        state.toggle()
        state.toggle()
        #expect(state.shown == .white)
    }

    @Test func choosingBlackAgainSwitchesBack() {
        var state = CurtainState(shown: .white)
        state.shown.toggle(.black)
        #expect(state.shown == .black)
        state.toggle()
        state.toggle()
        #expect(state.shown == .black)
    }

    // Turning the curtain off never changes the choice.
    @Test func hidingKeepsTheChoice() {
        var state = CurtainState(shown: .white)
        state.shown = .none
        #expect(state.choice == .white)
        state.shown.set(.black, shown: false)
        #expect(state.choice == .white)
    }

    // The button's menu picks the kind without showing it (CUR-01, changed 2026-12-03).
    @Test func choosingWhileOffOnlyRemembersIt() {
        var state = CurtainState()
        state.choose(.white)
        #expect(state.shown == .none)
        #expect(state.choice == .white)
        state.toggle()
        #expect(state.shown == .white)
    }

    @Test func choosingWhileOnSwitchesTheKind() {
        var state = CurtainState(shown: .black)
        state.choose(.white)
        #expect(state.shown == .white)
        state.choose(.freeze)
        #expect(state.isFrozen)
        #expect(state.shown == .none)
        state.choose(.black)
        #expect(state.shown == .black)
        #expect(!state.isFrozen)
    }

    // The freeze is one of the button's kinds (CUR-05).
    @Test func buttonFreezesOnceFreezeIsChosen() {
        var state = CurtainState()
        state.choose(.freeze)
        #expect(!state.isOn)
        state.toggle()
        #expect(state.isFrozen)
        #expect(state.isOn)
        state.toggle()
        #expect(!state.isFrozen)
        #expect(state.choice == .freeze)
    }

    // F, the menu item or the remote freeze: the button freezes next time too.
    @Test func freezingMakesFreezeTheChoice() {
        var state = CurtainState()
        state.toggleFreeze()
        #expect(state.choice == .freeze)
        state.shown = .black
        #expect(state.choice == .black)
    }

    // A break is not the button's to end: the button shows the chosen kind instead.
    @Test func buttonDuringABreakShowsTheChoice() {
        var state = CurtainState()
        state.breakCountdown = BreakCountdown(seconds: 300)
        #expect(!state.isOn)
        state.toggle()
        #expect(state.shown == .black)
        #expect(state.breakCountdown == nil)
    }

    @Test func initFromShownCurtain() {
        #expect(CurtainState(shown: .white).choice == .white)
        #expect(CurtainState(shown: .none).choice == .black)
        #expect(CurtainState(shown: .white).isOn)
    }
}

// Freeze, curtain and break exclude each other (CUR-05).
@Suite
struct FreezeTests {
    @Test func startsUnfrozen() {
        let state = CurtainState()
        #expect(!state.isFrozen)
        #expect(!state.holdsAudience)
    }

    @Test func toggleFreezes() {
        var state = CurtainState()
        state.toggleFreeze()
        #expect(state.isFrozen)
        #expect(state.holdsAudience)
        state.toggleFreeze()
        #expect(!state.isFrozen)
    }

    @Test func freezingHidesTheCurtain() {
        var state = CurtainState(shown: .white)
        state.isFrozen = true
        #expect(state.shown == .none)
        // The curtain button ends the freeze; the next press freezes again.
        state.toggle()
        #expect(!state.isFrozen)
        #expect(state.shown == .none)
        state.toggle()
        #expect(state.isFrozen)
    }

    @Test func curtainEndsTheFreeze() {
        var state = CurtainState()
        state.isFrozen = true
        state.shown = .black
        #expect(!state.isFrozen)
        #expect(state.shown == .black)
    }

    @Test func breakEndsTheFreeze() {
        var state = CurtainState()
        state.isFrozen = true
        state.breakCountdown = BreakCountdown(seconds: 60)
        #expect(!state.isFrozen)
        #expect(state.breakCountdown != nil)
    }

    @Test func freezingEndsTheBreak() {
        var state = CurtainState()
        state.breakCountdown = BreakCountdown(seconds: 60)
        state.toggleFreeze()
        #expect(state.isFrozen)
        #expect(state.breakCountdown == nil)
        let ended = state.endBreak()
        #expect(!ended)
        #expect(state.isFrozen)
    }

    @Test func hidingTheCurtainKeepsTheFreeze() {
        var state = CurtainState()
        state.isFrozen = true
        // Hiding a color that is not shown, e.g. from the menu, changes nothing.
        state.shown.set(.black, shown: false)
        #expect(state.isFrozen)
    }

    @Test func holdsAudienceForEachCover() {
        #expect(CurtainState(shown: .black).holdsAudience)
        var state = CurtainState()
        state.breakCountdown = BreakCountdown(seconds: 1)
        #expect(state.holdsAudience)
    }

    @Test func turnOffEndsCurtainAndFreezeButKeepsTheBreak() {
        var state = CurtainState(shown: .white)
        state.turnOff()
        #expect(!state.isOn)
        #expect(state.choice == .white)

        state.toggleFreeze()
        state.turnOff()
        #expect(!state.isFrozen)
        #expect(state.choice == .freeze)

        state.breakCountdown = BreakCountdown(seconds: 60)
        state.turnOff()
        #expect(state.breakCountdown != nil)
    }
}
