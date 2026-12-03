import SlidePilotCore
import Testing

@Suite
struct PresentationWindowLifecycleTests {
    typealias Lifecycle = PresentationWindowLifecycle<Int>
    typealias Destination = Lifecycle.Destination
    typealias State = Lifecycle.State
    typealias Event = Lifecycle.Event
    typealias Effect = Lifecycle.Effect

    // Screens: 1 has the presenter, 2 and 3 are external.
    static let onTwo = Destination(screen: 2)
    static let onThree = Destination(screen: 3)
    /// Presentation Display: the presentation takes the presenter's screen, which moves to 2.
    static let swap = Destination(screen: 1, presenterScreen: 2)
    /// A screen change: the presenter is put back once the new window is there.
    static let afterScreenChange = Destination(screen: 3, restoresPresenter: true)

    /// One example of every state, with each `AfterOpening` of `opening`.
    static let states: [State] = [
        .idle,
        .opening(onTwo, then: .present),
        .opening(afterScreenChange, then: .present),
        .opening(onTwo, then: .end),
        .opening(onTwo, then: .reopen(swap)),
        .presenting(on: 2),
        .closingForReopen(swap),
        .closingForReopen(onThree),
        .ending,
    ]

    /// One example of every event.
    static let events: [Event] = [
        .start(onThree),
        .windowAttached,
        .windowClosed,
        .windowDidNotOpen,
        .end,
        .reopen(onThree),
        .documentClosed,
        .windowMoved(to: 3),
    ]

    struct Row: Sendable, CustomTestStringConvertible {
        let state: State
        let event: Event
        let next: State
        let effects: [Effect]

        var testDescription: String { "\(state) + \(event)" }
    }

    /// Every state against every event: the expected state and effects.
    static let table: [Row] = [
        // idle
        Row(state: .idle, event: .windowDidNotOpen, next: .idle, effects: []),
        Row(state: .idle, event: .start(onThree), next: .opening(onThree, then: .present),
            effects: [.startTrial, .rememberPresenterPlace, .openWindow(on: 3)]),
        Row(state: .idle, event: .windowAttached, next: .idle, effects: [.rejectWindow]),
        Row(state: .idle, event: .windowClosed, next: .idle, effects: []),
        Row(state: .idle, event: .end, next: .idle, effects: []),
        Row(state: .idle, event: .reopen(onThree), next: .idle, effects: []),
        Row(state: .idle, event: .documentClosed, next: .idle,
            effects: [.closeWindow, .stopTrial(keepingPendingOffer: false)]),
        Row(state: .idle, event: .windowMoved(to: 3), next: .idle, effects: []),

        // opening, then present
        Row(state: .opening(onTwo, then: .present), event: .windowDidNotOpen, next: .idle, effects: [.stopTrial(keepingPendingOffer: true)]),
        Row(state: .opening(onTwo, then: .present), event: .start(onThree), next: .opening(onTwo, then: .present), effects: []),
        Row(state: .opening(onTwo, then: .present), event: .windowAttached, next: .presenting(on: 2),
            effects: [.adoptWindow, .setUpWindow]),
        Row(state: .opening(onTwo, then: .present), event: .windowClosed, next: .idle,
            effects: [.stopTrial(keepingPendingOffer: true)]),
        Row(state: .opening(onTwo, then: .present), event: .end, next: .opening(onTwo, then: .end), effects: []),
        Row(state: .opening(onTwo, then: .present), event: .reopen(onThree),
            next: .opening(onTwo, then: .reopen(onThree)), effects: []),
        Row(state: .opening(onTwo, then: .present), event: .documentClosed, next: .idle,
            effects: [.closeWindow, .stopTrial(keepingPendingOffer: false)]),
        Row(state: .opening(onTwo, then: .present), event: .windowMoved(to: 3), next: .opening(onTwo, then: .present), effects: []),

        // opening after a screen change, then present
        Row(state: .opening(afterScreenChange, then: .present), event: .windowDidNotOpen, next: .idle, effects: [.stopTrial(keepingPendingOffer: true)]),
        Row(state: .opening(afterScreenChange, then: .present), event: .start(onThree),
            next: .opening(afterScreenChange, then: .present), effects: []),
        Row(state: .opening(afterScreenChange, then: .present), event: .windowAttached, next: .presenting(on: 3),
            effects: [.adoptWindow, .setUpWindow, .restorePresenterPlace]),
        Row(state: .opening(afterScreenChange, then: .present), event: .windowClosed, next: .idle,
            effects: [.stopTrial(keepingPendingOffer: true)]),
        Row(state: .opening(afterScreenChange, then: .present), event: .end,
            next: .opening(afterScreenChange, then: .end), effects: []),
        Row(state: .opening(afterScreenChange, then: .present), event: .reopen(onTwo),
            next: .opening(afterScreenChange, then: .reopen(onTwo)), effects: []),
        Row(state: .opening(afterScreenChange, then: .present), event: .documentClosed, next: .idle,
            effects: [.closeWindow, .stopTrial(keepingPendingOffer: false)]),
        Row(state: .opening(afterScreenChange, then: .present), event: .windowMoved(to: 2),
            next: .opening(afterScreenChange, then: .present), effects: []),

        // opening, then end
        Row(state: .opening(onTwo, then: .end), event: .windowDidNotOpen, next: .idle, effects: [.stopTrial(keepingPendingOffer: true)]),
        Row(state: .opening(onTwo, then: .end), event: .start(onThree), next: .opening(onTwo, then: .end), effects: []),
        Row(state: .opening(onTwo, then: .end), event: .windowAttached, next: .ending, effects: [.adoptWindow, .closeWindow]),
        Row(state: .opening(onTwo, then: .end), event: .windowClosed, next: .idle,
            effects: [.stopTrial(keepingPendingOffer: true)]),
        Row(state: .opening(onTwo, then: .end), event: .end, next: .opening(onTwo, then: .end), effects: []),
        Row(state: .opening(onTwo, then: .end), event: .reopen(onThree), next: .opening(onTwo, then: .end), effects: []),
        Row(state: .opening(onTwo, then: .end), event: .documentClosed, next: .idle,
            effects: [.closeWindow, .stopTrial(keepingPendingOffer: false)]),
        Row(state: .opening(onTwo, then: .end), event: .windowMoved(to: 3), next: .opening(onTwo, then: .end), effects: []),

        // opening, then reopen
        Row(state: .opening(onTwo, then: .reopen(swap)), event: .windowDidNotOpen, next: .idle, effects: [.stopTrial(keepingPendingOffer: true)]),
        Row(state: .opening(onTwo, then: .reopen(swap)), event: .start(onThree),
            next: .opening(onTwo, then: .reopen(swap)), effects: []),
        Row(state: .opening(onTwo, then: .reopen(swap)), event: .windowAttached, next: .closingForReopen(swap),
            effects: [.adoptWindow, .closeWindow]),
        Row(state: .opening(onTwo, then: .reopen(swap)), event: .windowClosed, next: .opening(swap, then: .present),
            effects: [.movePresenter(to: 2), .rememberPresenterPlace, .openWindow(on: 1)]),
        Row(state: .opening(onTwo, then: .reopen(swap)), event: .end, next: .opening(onTwo, then: .end), effects: []),
        Row(state: .opening(onTwo, then: .reopen(swap)), event: .reopen(onThree),
            next: .opening(onTwo, then: .reopen(onThree)), effects: []),
        Row(state: .opening(onTwo, then: .reopen(swap)), event: .documentClosed, next: .idle,
            effects: [.closeWindow, .stopTrial(keepingPendingOffer: false)]),
        Row(state: .opening(onTwo, then: .reopen(swap)), event: .windowMoved(to: 3),
            next: .opening(onTwo, then: .reopen(swap)), effects: []),

        // presenting
        Row(state: .presenting(on: 2), event: .windowDidNotOpen, next: .presenting(on: 2), effects: []),
        Row(state: .presenting(on: 2), event: .start(onThree), next: .presenting(on: 2), effects: [.showWindow]),
        Row(state: .presenting(on: 2), event: .windowAttached, next: .presenting(on: 2), effects: [.rejectWindow]),
        Row(state: .presenting(on: 2), event: .windowClosed, next: .idle, effects: [.stopTrial(keepingPendingOffer: true)]),
        Row(state: .presenting(on: 2), event: .end, next: .ending, effects: [.closeWindow]),
        Row(state: .presenting(on: 2), event: .reopen(onThree), next: .closingForReopen(onThree), effects: [.closeWindow]),
        Row(state: .presenting(on: 2), event: .documentClosed, next: .idle,
            effects: [.closeWindow, .stopTrial(keepingPendingOffer: false)]),
        Row(state: .presenting(on: 2), event: .windowMoved(to: 3), next: .presenting(on: 3), effects: []),

        // closing for a reopen with a swap
        Row(state: .closingForReopen(swap), event: .windowDidNotOpen, next: .closingForReopen(swap), effects: []),
        Row(state: .closingForReopen(swap), event: .start(onThree), next: .closingForReopen(swap), effects: []),
        Row(state: .closingForReopen(swap), event: .windowAttached, next: .closingForReopen(swap), effects: [.rejectWindow]),
        Row(state: .closingForReopen(swap), event: .windowClosed, next: .opening(swap, then: .present),
            effects: [.movePresenter(to: 2), .rememberPresenterPlace, .openWindow(on: 1)]),
        Row(state: .closingForReopen(swap), event: .end, next: .ending, effects: []),
        Row(state: .closingForReopen(swap), event: .reopen(onThree), next: .closingForReopen(onThree), effects: []),
        Row(state: .closingForReopen(swap), event: .documentClosed, next: .idle,
            effects: [.closeWindow, .stopTrial(keepingPendingOffer: false)]),
        Row(state: .closingForReopen(swap), event: .windowMoved(to: 3), next: .closingForReopen(swap), effects: []),

        // closing for a reopen without a swap
        Row(state: .closingForReopen(onThree), event: .windowDidNotOpen, next: .closingForReopen(onThree), effects: []),
        Row(state: .closingForReopen(onThree), event: .start(onTwo), next: .closingForReopen(onThree), effects: []),
        Row(state: .closingForReopen(onThree), event: .windowAttached, next: .closingForReopen(onThree), effects: [.rejectWindow]),
        Row(state: .closingForReopen(onThree), event: .windowClosed, next: .opening(onThree, then: .present),
            effects: [.openWindow(on: 3)]),
        Row(state: .closingForReopen(onThree), event: .end, next: .ending, effects: []),
        Row(state: .closingForReopen(onThree), event: .reopen(swap), next: .closingForReopen(swap), effects: []),
        Row(state: .closingForReopen(onThree), event: .documentClosed, next: .idle,
            effects: [.closeWindow, .stopTrial(keepingPendingOffer: false)]),
        Row(state: .closingForReopen(onThree), event: .windowMoved(to: 2), next: .closingForReopen(onThree), effects: []),

        // ending
        Row(state: .ending, event: .windowDidNotOpen, next: .ending, effects: []),
        Row(state: .ending, event: .start(onThree), next: .ending, effects: []),
        Row(state: .ending, event: .windowAttached, next: .ending, effects: [.rejectWindow]),
        Row(state: .ending, event: .windowClosed, next: .idle, effects: [.stopTrial(keepingPendingOffer: true)]),
        Row(state: .ending, event: .end, next: .ending, effects: []),
        Row(state: .ending, event: .reopen(onThree), next: .ending, effects: []),
        Row(state: .ending, event: .documentClosed, next: .idle,
            effects: [.closeWindow, .stopTrial(keepingPendingOffer: false)]),
        Row(state: .ending, event: .windowMoved(to: 3), next: .ending, effects: []),
    ]

    @Test(arguments: table)
    func transition(_ row: Row) {
        var lifecycle = Lifecycle(state: row.state)
        let effects = lifecycle.handle(row.event)
        #expect(lifecycle.state == row.next)
        #expect(effects == row.effects)
    }

    /// The table has a row for every state and every kind of event.
    @Test func tableCoversEveryStateAndEvent() {
        for state in Self.states {
            for event in Self.events {
                #expect(
                    Self.table.contains { $0.state == state && Self.kind($0.event) == Self.kind(event) },
                    "missing \(state) + \(event)"
                )
            }
        }
    }

    private static func kind(_ event: Event) -> String {
        switch event {
        case .start: "start"
        case .windowAttached: "windowAttached"
        case .windowClosed: "windowClosed"
        case .windowDidNotOpen: "windowDidNotOpen"
        case .end: "end"
        case .reopen: "reopen"
        case .documentClosed: "documentClosed"
        case .windowMoved: "windowMoved"
        }
    }

    // MARK: Running and presenting

    @Test func runsInEveryStateButIdle() {
        for state in Self.states {
            let lifecycle = Lifecycle(state: state)
            #expect(lifecycle.isRunning == (state != .idle))
            #expect(lifecycle.isPresenting == (state == .presenting(on: 2)))
        }
    }

    @Test func screenIsWhereThePresentationIsOrWillBe() {
        #expect(Lifecycle(state: .idle).screen == nil)
        #expect(Lifecycle(state: .opening(Self.onTwo, then: .present)).screen == 2)
        #expect(Lifecycle(state: .opening(Self.onTwo, then: .reopen(Self.onThree))).screen == 3)
        #expect(Lifecycle(state: .opening(Self.onTwo, then: .end)).screen == nil)
        #expect(Lifecycle(state: .presenting(on: 2)).screen == 2)
        #expect(Lifecycle(state: .closingForReopen(Self.onThree)).screen == 3)
        #expect(Lifecycle(state: .ending).screen == nil)
    }

    /// The window's own screen wins while it presents: the user may have moved its Space.
    @Test func presentationScreenPrefersTheWindowWhilePresenting() {
        #expect(Lifecycle(state: .presenting(on: 2)).presentationScreen(windowScreen: 3) == 3)
        #expect(Lifecycle(state: .presenting(on: 2)).presentationScreen(windowScreen: nil) == 2)
        // The old window is still on 2 while it closes; the menu shows where it goes.
        #expect(Lifecycle(state: .closingForReopen(Self.onThree)).presentationScreen(windowScreen: 2) == 3)
    }

    // MARK: Named sequences

    private func run(_ events: [Event], from state: State = .idle) -> (Lifecycle, [Effect]) {
        var lifecycle = Lifecycle(state: state)
        var effects: [Effect] = []
        for event in events {
            effects += lifecycle.handle(event)
        }
        return (lifecycle, effects)
    }

    private func count(_ effect: Effect, in effects: [Effect]) -> Int {
        effects.filter { $0 == effect }.count
    }

    @Test func startTwiceOpensOneWindowWithOneTrial() {
        let (lifecycle, effects) = run([.start(Self.onTwo), .start(Self.onTwo), .windowAttached, .start(Self.onTwo)])
        #expect(lifecycle.state == .presenting(on: 2))
        #expect(count(.openWindow(on: 2), in: effects) == 1)
        #expect(count(.startTrial, in: effects) == 1)
        #expect(effects.last == .showWindow)
    }

    @Test func endWhileOpeningClosesTheWindowWhenItAttaches() {
        let (lifecycle, effects) = run([.start(Self.onTwo), .end, .windowAttached, .windowClosed])
        #expect(lifecycle.state == .idle)
        #expect(!effects.contains(.setUpWindow))
        #expect(effects.suffix(3) == [.adoptWindow, .closeWindow, .stopTrial(keepingPendingOffer: true)])
    }

    @Test func endWhileAReopenedWindowOpensIsNotLost() {
        let (lifecycle, effects) = run(
            [.reopen(Self.onThree), .windowClosed, .end, .windowAttached, .windowClosed],
            from: .presenting(on: 2)
        )
        #expect(lifecycle.state == .idle)
        #expect(!effects.contains(.setUpWindow))
        #expect(effects.last == .stopTrial(keepingPendingOffer: true))
    }

    @Test func reopenWhileOpeningHappensWhenTheWindowAttaches() {
        let (lifecycle, effects) = run([.start(Self.onTwo), .reopen(Self.swap), .windowAttached, .windowClosed, .windowAttached])
        #expect(lifecycle.state == .presenting(on: 1))
        #expect(count(.startTrial, in: effects) == 1)
        #expect(effects.suffix(7) == [
            .adoptWindow, .closeWindow,
            .movePresenter(to: 2), .rememberPresenterPlace, .openWindow(on: 1),
            .adoptWindow, .setUpWindow,
        ])
    }

    @Test func twoReopensInARowOpenOnlyTheLast() {
        let (lifecycle, effects) = run(
            [.reopen(Self.onThree), .reopen(Self.swap), .windowClosed, .windowAttached],
            from: .presenting(on: 2)
        )
        #expect(lifecycle.state == .presenting(on: 1))
        #expect(count(.closeWindow, in: effects) == 1)
        #expect(!effects.contains(.openWindow(on: 3)))
        #expect(count(.openWindow(on: 1), in: effects) == 1)
    }

    @Test func endWhileClosingForAReopenEndsForGood() {
        let (lifecycle, effects) = run([.reopen(Self.onThree), .end, .windowClosed], from: .presenting(on: 2))
        #expect(lifecycle.state == .idle)
        #expect(!effects.contains { if case .openWindow = $0 { true } else { false } })
        #expect(effects.last == .stopTrial(keepingPendingOffer: true))
    }

    @Test func aWindowClosedByTheUserEndsThePresentation() {
        let (lifecycle, effects) = run([.start(Self.onTwo), .windowAttached, .windowClosed])
        #expect(lifecycle.state == .idle)
        #expect(effects.last == .stopTrial(keepingPendingOffer: true))
    }

    @Test func closingTheDocumentEndsEveryStateAndDropsTheOffer() {
        for state in Self.states {
            var lifecycle = Lifecycle(state: state)
            #expect(lifecycle.handle(.documentClosed) == [.closeWindow, .stopTrial(keepingPendingOffer: false)])
            #expect(lifecycle.state == .idle)
        }
    }

    @Test func aWindowAttachingAfterTheDocumentClosedIsClosedAgain() {
        let (lifecycle, effects) = run([.start(Self.onTwo), .documentClosed, .windowAttached])
        #expect(lifecycle.state == .idle)
        #expect(effects.last == .rejectWindow)
        #expect(!effects.contains(.setUpWindow))
    }

    @Test func aScreenChangePutsThePresenterBackOnceTheNewWindowIsThere() {
        let (_, effects) = run([.reopen(Self.afterScreenChange), .windowClosed], from: .presenting(on: 2))
        #expect(!effects.contains(.restorePresenterPlace))
        var lifecycle = Lifecycle(state: .opening(Self.afterScreenChange, then: .present))
        #expect(lifecycle.handle(.windowAttached).last == .restorePresenterPlace)
    }

    @Test func aWindowThatNeverComesEndsThePresentationAndALateOneIsRejected() {
        let (lifecycle, effects) = run([.start(Self.onTwo), .windowDidNotOpen, .windowAttached])
        #expect(lifecycle.state == .idle)
        #expect(effects.suffix(2) == [.stopTrial(keepingPendingOffer: true), .rejectWindow])
    }

    @Test func aMoveIsTakenOnlyWhilePresenting() {
        var lifecycle = Lifecycle(state: .presenting(on: 2))
        _ = lifecycle.handle(.windowMoved(to: 3))
        #expect(lifecycle.screen == 3)
        _ = lifecycle.handle(.reopen(Self.onTwo))
        _ = lifecycle.handle(.windowMoved(to: 1))
        #expect(lifecycle.screen == 2)
    }

    /// PRO-03: with Pro missing, no order of reopens, late windows, moves and starts stops the
    /// trial while a reopen is pending, or starts a new one while the presentation runs.
    @Test func noSequenceWithAReopenStopsOrRestartsTheTrial() {
        let events: [Event] = [
            .windowAttached, .windowClosed, .end, .reopen(Self.onThree), .reopen(Self.swap),
            .reopen(Self.afterScreenChange), .windowMoved(to: 3), .start(Self.onTwo),
        ]
        var checked = 0
        func explore(_ lifecycle: Lifecycle, depth: Int) {
            guard depth > 0 else { return }
            let pendingReopen = switch lifecycle.state {
            case .closingForReopen, .opening(_, then: .reopen): true
            default: false
            }
            for event in events {
                var next = lifecycle
                let effects = next.handle(event)
                if effects.contains(.startTrial) {
                    #expect(lifecycle.state == .idle, "\(lifecycle.state) + \(event)")
                }
                if effects.contains(where: { if case .stopTrial = $0 { true } else { false } }) {
                    // Only the window closing for good ends it: by the user, or after End.
                    #expect(event == .windowClosed && !pendingReopen, "\(lifecycle.state) + \(event)")
                }
                checked += 1
                explore(next, depth: depth - 1)
            }
        }
        for state in Self.states {
            explore(Lifecycle(state: state), depth: 5)
        }
        #expect(checked > 10000)
    }

    // MARK: Keyboard and hidden presenter (DOC-06)

    @Test func keyboardGoesToThePresentationOnlyOnThePresentersScreen() {
        #expect(Lifecycle.keyboardWindow(presentationScreen: 1, presenterScreen: 1) == .presentation)
        #expect(Lifecycle.keyboardWindow(presentationScreen: 2, presenterScreen: 1) == .presenter)
        #expect(Lifecycle.keyboardWindow(presentationScreen: nil, presenterScreen: 1) == .presenter)
    }

    @Test func presenterIsHiddenWhileThePresentationOnItsScreenHasTheKeyboard() {
        let running = Lifecycle(state: .presenting(on: 1))
        #expect(running.presenterIsHidden(presentationScreen: 1, presenterScreen: 1, keyWindow: .presentation, wasHidden: false))
        #expect(!running.presenterIsHidden(presentationScreen: 1, presenterScreen: 1, keyWindow: .presenter, wasHidden: true))
        #expect(!running.presenterIsHidden(presentationScreen: 2, presenterScreen: 1, keyWindow: .presentation, wasHidden: true))
        // Another window has the keyboard: nothing changes.
        #expect(running.presenterIsHidden(presentationScreen: 1, presenterScreen: 1, keyWindow: nil, wasHidden: true))
        #expect(!running.presenterIsHidden(presentationScreen: 1, presenterScreen: 1, keyWindow: nil, wasHidden: false))
        // Nothing presents: never hidden.
        #expect(!Lifecycle().presenterIsHidden(presentationScreen: 1, presenterScreen: 1, keyWindow: .presentation, wasHidden: true))
    }

    /// The lid closes: the presenter's screen is gone and macOS moves it onto the
    /// presentation's screen, so the presentation takes the keyboard and hides it.
    @Test func presenterMovedOntoThePresentationsScreenIsHidden() {
        let running = Lifecycle(state: .presenting(on: 2))
        let keyboard = Lifecycle.keyboardWindow(presentationScreen: 2, presenterScreen: 2)
        #expect(keyboard == .presentation)
        #expect(running.presenterIsHidden(presentationScreen: 2, presenterScreen: 2, keyWindow: keyboard, wasHidden: false))
    }

    @Test func fullScreenIsAskedForOnceMoreOnlyIfNothingStarted() {
        let presenting = Lifecycle(state: .presenting(on: 2))
        #expect(presenting.retriesFullScreen(isFullScreen: false, didStartEntering: false))
        #expect(!presenting.retriesFullScreen(isFullScreen: true, didStartEntering: false))
        #expect(!presenting.retriesFullScreen(isFullScreen: false, didStartEntering: true))
        #expect(!Lifecycle(state: .ending).retriesFullScreen(isFullScreen: false, didStartEntering: false))
        #expect(!Lifecycle(state: .closingForReopen(Self.onThree)).retriesFullScreen(isFullScreen: false, didStartEntering: false))
    }
}
