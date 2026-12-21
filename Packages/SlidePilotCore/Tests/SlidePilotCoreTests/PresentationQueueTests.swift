import SlidePilotCore
import Testing

@Suite("Presentation queue")
struct PresentationQueueTests {
    private typealias Queue = PresentationQueue<String, Int>
    private typealias Presentations = Queue.Presentations

    /// The queue behind a reference: `#expect` cannot call a mutating method.
    private final class Box {
        private var queue = Queue()

        var isIdle: Bool { queue.isIdle }

        func admit(_ request: String, window: Presentations, now: ContinuousClock.Instant) -> Bool {
            queue.admit(request, window: window, now: now)
        }

        func withdraw(_ request: String) {
            queue.withdraw(request)
        }
    }

    private let start = ContinuousClock.now

    private func after(_ duration: Duration) -> ContinuousClock.Instant {
        start.advanced(by: duration)
    }

    @Test("A request is admitted right away while nothing is on its way in")
    func admittedRightAway() {
        let queue = Box()
        #expect(queue.admit("settings", window: Presentations(), now: start))
    }

    @Test("A request over a presentation that is fully shown is admitted right away")
    func admittedOverShownPresentation() {
        let queue = Box()
        let window = Presentations(presented: [1])
        #expect(queue.admit("alert", window: window, now: start))
    }

    @Test("A request waits while another presentation is animating in")
    func waitsWhileAnotherAnimatesIn() {
        let queue = Box()
        let animating = Presentations(presented: [1], isPresenting: true)
        #expect(!queue.admit("settings", window: animating, now: start))
        let shown = Presentations(presented: [1])
        #expect(queue.admit("settings", window: shown, now: after(.milliseconds(400))))
    }

    @Test("A second request waits until the first is fully shown")
    func secondWaitsForFirst() {
        let queue = Box()
        #expect(queue.admit("import", window: Presentations(), now: start))
        // SwiftUI has not presented the file dialog yet: UIKit shows nothing.
        #expect(!queue.admit("settings", window: Presentations(), now: after(.milliseconds(100))))
        let animating = Presentations(presented: [1], isPresenting: true)
        #expect(!queue.admit("settings", window: animating, now: after(.milliseconds(300))))
        let shown = Presentations(presented: [1])
        #expect(queue.admit("settings", window: shown, now: after(.milliseconds(700))))
    }

    @Test("Two requests in the same moment are admitted one after the other")
    func sameMoment() {
        let queue = Box()
        #expect(queue.admit("alert", window: Presentations(), now: start))
        #expect(!queue.admit("sheet", window: Presentations(), now: start))
    }

    @Test("Asking again for an admitted request changes nothing")
    func admittedTwice() {
        let queue = Box()
        #expect(queue.admit("settings", window: Presentations(), now: start))
        let animating = Presentations(presented: [1], isPresenting: true)
        #expect(queue.admit("settings", window: animating, now: after(.milliseconds(50))))
        #expect(!queue.admit("alert", window: animating, now: after(.milliseconds(60))))
    }

    @Test("What was presented before the first request does not count as its presentation")
    func earlierPresentationDoesNotCount() {
        let queue = Box()
        // An alert over the settings sheet: SwiftUI has it, UIKit not yet.
        let sheet = Presentations(presented: [1])
        #expect(queue.admit("alert", window: sheet, now: start))
        #expect(!queue.admit("other", window: sheet, now: after(.milliseconds(100))))
        let both = Presentations(presented: [1, 2])
        #expect(queue.admit("other", window: both, now: after(.milliseconds(600))))
    }

    @Test("A withdrawn request no longer holds up the next one")
    func withdrawn() {
        let queue = Box()
        #expect(queue.admit("settings", window: Presentations(), now: start))
        queue.withdraw("settings")
        #expect(queue.isIdle)
        #expect(queue.admit("alert", window: Presentations(), now: after(.milliseconds(10))))
    }

    @Test("Withdrawing a waiting request leaves the admitted one alone")
    func withdrawingWaitingRequest() {
        let queue = Box()
        #expect(queue.admit("import", window: Presentations(), now: start))
        #expect(!queue.admit("settings", window: Presentations(), now: start))
        queue.withdraw("settings")
        #expect(!queue.isIdle)
        #expect(!queue.admit("alert", window: Presentations(), now: after(.milliseconds(10))))
    }

    @Test("A request that never shows holds up the next one only for the timeout")
    func neverShown() {
        let queue = Box()
        #expect(queue.admit("lost", window: Presentations(), now: start))
        #expect(!queue.admit("settings", window: Presentations(), now: after(Queue.startTimeout - .milliseconds(1))))
        #expect(queue.admit("settings", window: Presentations(), now: after(Queue.startTimeout)))
    }

    @Test("After the timeout a request still waits for a presentation that is animating in")
    func timeoutWhileAnimating() {
        let queue = Box()
        #expect(queue.admit("import", window: Presentations(), now: start))
        let animating = Presentations(presented: [1], isPresenting: true)
        #expect(!queue.admit("settings", window: animating, now: after(Queue.startTimeout)))
        #expect(queue.admit("settings", window: Presentations(presented: [1]), now: after(Queue.startTimeout + .milliseconds(400))))
    }

    @Test("The queue is idle until a request is admitted")
    func idle() {
        let queue = Box()
        #expect(queue.isIdle)
        let animating = Presentations(presented: [1], isPresenting: true)
        #expect(!queue.admit("settings", window: animating, now: start))
        #expect(queue.isIdle)
        #expect(queue.admit("settings", window: Presentations(presented: [1]), now: after(.milliseconds(400))))
        #expect(!queue.isIdle)
    }
}
