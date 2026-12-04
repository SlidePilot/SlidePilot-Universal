import CoreGraphics
import SlidePilotCore
import Testing

@Suite
struct PresentationScreenPolicyTests {
    typealias Policy = PresentationScreenPolicy

    @Test func startsWhenOpeningOnlyWithSecondScreen() {
        #expect(!Policy.startsWhenOpening(screenCount: 1))
        #expect(Policy.startsWhenOpening(screenCount: 2))
        #expect(Policy.startsWhenOpening(screenCount: 3))
    }

    @Test func singleScreenIsShared() {
        #expect(Policy.screen(in: [1], presenterScreen: 1) == 1)
        #expect(Policy.screen(in: [Int](), presenterScreen: nil) == nil)
    }

    // A full-screen presentation on the presenter's screen hides the presenter.
    @Test func presentationHidesPresenterOnlyOnTheSameScreen() {
        #expect(Policy.presentationHidesPresenter(presentationScreen: 1, presenterScreen: 1))
        #expect(!Policy.presentationHidesPresenter(presentationScreen: 2, presenterScreen: 1))
        #expect(!Policy.presentationHidesPresenter(presentationScreen: 1, presenterScreen: Int?.none))
        #expect(!Policy.presentationHidesPresenter(presentationScreen: Int?.none, presenterScreen: 1))
    }

    // DOC-05: the second screen.
    @Test func prefersTheSecondScreen() {
        #expect(Policy.screen(in: [1, 2], presenterScreen: 1) == 2)
        #expect(Policy.screen(in: [1, 2, 3], presenterScreen: nil) == 2)
    }

    @Test func avoidsPresenterScreen() {
        #expect(Policy.screen(in: [1, 2], presenterScreen: 2) == 1)
        #expect(Policy.screen(in: [1, 2, 3], presenterScreen: 2) == 1)
    }

    // Test M3 of the findings: a screen plugged in while presenting on the built-in screen.
    @Test func addedScreenTakesOverSharedPresentation() {
        let reaction = Policy.reaction(previous: [1], current: [1, 2], presentationScreen: 1, presenterScreen: 1)
        #expect(reaction == .reopen(on: 2))
    }

    @Test func presentationOnOwnScreenStays() {
        let reaction = Policy.reaction(previous: [1, 2], current: [1, 2, 3], presentationScreen: 2, presenterScreen: 1)
        #expect(reaction == .keep)
    }

    @Test func removedScreenReopensOnRemainingScreen() {
        #expect(Policy.reaction(previous: [1, 2], current: [1], presentationScreen: 2, presenterScreen: 1) == .reopen(on: 1))
        #expect(Policy.reaction(previous: [1, 2, 3], current: [1, 3], presentationScreen: 2, presenterScreen: 1) == .reopen(on: 3))
    }

    @Test func removingAnotherScreenKeepsPresentation() {
        let reaction = Policy.reaction(previous: [1, 2, 3], current: [1, 2], presentationScreen: 2, presenterScreen: 1)
        #expect(reaction == .keep)
    }

    // A closed lid: the presenter's screen goes, the presentation keeps its own. The app then
    // hands out the keyboard again (PresentationWindowLifecycle.keyboardWindow).
    @Test func removingThePresentersScreenKeepsPresentation() {
        let reaction = Policy.reaction(previous: [1, 2], current: [2], presentationScreen: 2, presenterScreen: 1)
        #expect(reaction == .keep)
    }

    @Test func unchangedScreensKeepPresentation() {
        #expect(Policy.reaction(previous: [1], current: [1], presentationScreen: 1, presenterScreen: 1) == .keep)
        #expect(Policy.reaction(previous: [1, 2], current: [1, 2], presentationScreen: 2, presenterScreen: 1) == .keep)
    }

    @Test func unknownPresentationScreenKeepsPresentation() {
        #expect(Policy.reaction(previous: [1], current: [1, 2], presentationScreen: nil, presenterScreen: 1) == .keep)
    }

    // Hardware test M3: macOS moved the presenter to the new screen together with the presentation.
    @Test func presenterReturnsWhenMovedOntoPresentationScreen() {
        #expect(Policy.presenterShouldReturn(from: 2, to: 1, presentationScreen: 2, screens: [1, 2]))
    }

    @Test func presenterStaysWhenNotOnPresentationScreen() {
        #expect(!Policy.presenterShouldReturn(from: 3, to: 1, presentationScreen: 2, screens: [1, 2, 3]))
        #expect(!Policy.presenterShouldReturn(from: 1, to: 1, presentationScreen: 2, screens: [1, 2]))
    }

    @Test func presenterStaysWhenPreviousScreenIsGone() {
        #expect(!Policy.presenterShouldReturn(from: 2, to: 1, presentationScreen: 2, screens: [2]))
        #expect(!Policy.presenterShouldReturn(from: nil, to: 1, presentationScreen: 2, screens: [1, 2]))
    }

    @Test func frameFollowsItsScreenWhenTheMainScreenChanges() {
        // The built-in screen was main at (0, 0); an external screen became main to its left.
        let saved = CGRect(x: 100, y: 50, width: 800, height: 600)
        let builtInBefore = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let builtInNow = CGRect(x: 1920, y: -100, width: 1512, height: 982)
        #expect(Policy.frame(saved, savedOn: builtInBefore, screenNowAt: builtInNow)
            == CGRect(x: 2020, y: -50, width: 800, height: 600))
        #expect(Policy.frame(saved, savedOn: builtInBefore, screenNowAt: builtInBefore) == saved)
    }
}

// The display chosen for the presentation (DOC-12).
@Suite
struct PresentationDisplayChoiceTests {
    typealias Policy = PresentationScreenPolicy
    typealias Placement = PresentationScreenPolicy.Placement<Int>

    @Test func withoutAChoiceTheDefaultRuleApplies() {
        #expect(Policy.placement(in: [1, 2], presenterScreen: 1, preferred: nil) == Placement(presentation: 2))
        #expect(Policy.placement(in: [1, 2], presenterScreen: 2, preferred: nil) == Placement(presentation: 1))
    }

    @Test func aChosenDisplayWins() {
        #expect(Policy.placement(in: [1, 2, 3], presenterScreen: 1, preferred: 3) == Placement(presentation: 3))
    }

    // A choice for a display that is gone does not count; neither on a single screen.
    @Test func aMissingOrSingleDisplayIgnoresTheChoice() {
        #expect(Policy.placement(in: [1, 2], presenterScreen: 1, preferred: 5) == Placement(presentation: 2))
        #expect(Policy.placement(in: [1], presenterScreen: 1, preferred: 1) == Placement(presentation: 1))
    }

    // The presenter is on the chosen display: it moves to where the default rule would
    // have put the presentation.
    @Test func presenterOnTheChosenDisplaySwaps() {
        #expect(Policy.placement(in: [1, 2], presenterScreen: 1, preferred: 1) == Placement(presentation: 1, presenter: 2))
        #expect(Policy.placement(in: [1, 2, 3], presenterScreen: 2, preferred: 2) == Placement(presentation: 2, presenter: 1))
        #expect(Policy.placement(in: [1, 2, 3], presenterScreen: 3, preferred: 3) == Placement(presentation: 3, presenter: 2))
    }

    @Test func movingToAFreeDisplayLeavesThePresenter() {
        #expect(Policy.move(to: 3, presentationScreen: 2, presenterScreen: 1) == Placement(presentation: 3))
    }

    @Test func movingToThePresentersDisplaySwaps() {
        #expect(Policy.move(to: 1, presentationScreen: 2, presenterScreen: 1) == Placement(presentation: 1, presenter: 2))
    }

    // A presentation that shared the presenter's screen goes, the presenter stays.
    @Test func movingASharedPresentationLeavesThePresenter() {
        #expect(Policy.move(to: 2, presentationScreen: 1, presenterScreen: 1) == Placement(presentation: 2))
        #expect(Policy.move(to: 1, presentationScreen: 1, presenterScreen: 1) == Placement(presentation: 1))
    }

    @Test func anAddedScreenThatWasChosenTakesThePresentation() {
        let reaction = Policy.reaction(previous: [1], current: [1, 2, 3], presentationScreen: 1, presenterScreen: 1, preferred: 3)
        #expect(reaction == .reopen(on: 3))
        let withoutChoice = Policy.reaction(previous: [1], current: [1, 2, 3], presentationScreen: 1, presenterScreen: 1)
        #expect(withoutChoice == .reopen(on: 2))
    }

    @Test func aRemovedScreenReopensOnTheChosenOne() {
        let reaction = Policy.reaction(previous: [1, 2, 3], current: [1, 3], presentationScreen: 2, presenterScreen: 1, preferred: 3)
        #expect(reaction == .reopen(on: 3))
        // Never on the presenter's screen while another one is free.
        let onPresenter = Policy.reaction(previous: [1, 2, 3], current: [1, 3], presentationScreen: 2, presenterScreen: 1, preferred: 1)
        #expect(onPresenter == .reopen(on: 3))
    }
}

@Suite
struct PresentationDisplayPreferencesTests {
    typealias Preferences = PresentationDisplayPreferences

    @Test func remembersPerSetOfDisplays() {
        var preferences = Preferences()
        preferences.remember("B", among: ["A", "B"])
        preferences.remember("C", among: ["A", "C"])
        #expect(preferences.preferredDisplay(among: ["A", "B"]) == "B")
        // The order on screen does not matter.
        #expect(preferences.preferredDisplay(among: ["B", "A"]) == "B")
        #expect(preferences.preferredDisplay(among: ["A", "C"]) == "C")
        #expect(preferences.preferredDisplay(among: ["A", "B", "C"]) == nil)
    }

    @Test func aSingleDisplayIsNotRemembered() {
        var preferences = Preferences()
        preferences.remember("A", among: ["A"])
        preferences.remember("C", among: ["A", "B"])
        #expect(preferences.choices.isEmpty)
    }

    @Test func roundTripsThroughTheStoredValue() {
        var preferences = Preferences()
        preferences.remember("B", among: ["A", "B"])
        let restored = Preferences(storedValue: preferences.storedValue as Any)
        #expect(restored.preferredDisplay(among: ["A", "B"]) == "B")
        #expect(Preferences(storedValue: 42).choices.isEmpty)
        #expect(Preferences(storedValue: nil).choices.isEmpty)
    }

    @Test func keepsOnlyTheNewestSets() {
        var preferences = Preferences()
        for index in 0...Preferences.maximumCount {
            preferences.remember("x\(index)", among: ["main", "x\(index)"])
        }
        #expect(preferences.choices.count == Preferences.maximumCount)
        #expect(preferences.preferredDisplay(among: ["main", "x0"]) == nil)
        #expect(preferences.preferredDisplay(among: ["main", "x1"]) == "x1")
    }
}
