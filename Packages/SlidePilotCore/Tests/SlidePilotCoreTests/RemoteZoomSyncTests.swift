import CoreGraphics
import Testing
@testable import SlidePilotCore

@Suite struct RemoteZoomSyncTests {
    private let start = ContinuousClock.now
    private let doubled = SlideZoom(scale: 2, origin: CGPoint(x: 0.25, y: 0.25))
    private let tripled = SlideZoom(scale: 3, origin: CGPoint(x: 0.1, y: 0.1))

    private func time(_ milliseconds: Int) -> ContinuousClock.Instant {
        start + .milliseconds(milliseconds)
    }

    @Test func sendsALocalChange() {
        var sync = RemoteZoomSync()
        #expect(sync.localChanged(to: doubled, at: time(0)) == .send)
        // The same zoom again, e.g. a redraw: nothing new.
        #expect(sync.localChanged(to: doubled, at: time(100)) == .none)
    }

    @Test func limitsTheRateAndKeepsTheLastValue() {
        var sync = RemoteZoomSync()
        #expect(sync.localChanged(to: doubled, at: time(0)) == .send)
        #expect(sync.localChanged(to: tripled, at: time(10)) == .wait(.milliseconds(23)))
        // Asked again after the wait, with the newest zoom.
        #expect(sync.localChanged(to: tripled, at: time(33)) == .send)
    }

    @Test func showsTheHostsZoom() {
        var sync = RemoteZoomSync()
        #expect(sync.hostChanged(to: doubled, local: SlideZoom(), at: time(0)) == .show(doubled))
        // Showing it changes the local zoom, which is not sent back.
        #expect(sync.localChanged(to: doubled, at: time(10)) == .none)
        #expect(sync.hostChanged(to: doubled, local: doubled, at: time(50)) == .none)
    }

    @Test func ignoresEchoesWhileTheOwnGestureRuns() {
        var sync = RemoteZoomSync()
        _ = sync.hostChanged(to: SlideZoom(), local: SlideZoom(), at: time(0))
        #expect(sync.localChanged(to: doubled, at: time(1000)) == .send)
        #expect(sync.localChanged(to: tripled, at: time(1100)) == .send)
        // The host's echo of the older value comes late; asked again once the gesture rests.
        #expect(sync.hostChanged(to: doubled, local: tripled, at: time(1200)) == .wait(.milliseconds(400)))
        #expect(sync.hostChanged(to: tripled, local: tripled, at: time(1600)) == .none)
    }

    @Test func showsAHostChangeAfterTheGesture() {
        var sync = RemoteZoomSync()
        #expect(sync.localChanged(to: doubled, at: time(0)) == .send)
        // The host changed the slide, which shows the whole slide (PRE-03).
        #expect(sync.hostChanged(to: SlideZoom(), local: doubled, at: time(600)) == .show(SlideZoom()))
    }

    @Test func showsTheHostsZoomAgainWhenItDroppedTheOwn() {
        var sync = RemoteZoomSync()
        _ = sync.hostChanged(to: SlideZoom(), local: SlideZoom(), at: time(0))
        // Sent for a slide the host had just left: it keeps its zoom and reports nothing new.
        #expect(sync.localChanged(to: doubled, at: time(1000)) == .send)
        // Asked again with the same host zoom once the echoes are over.
        #expect(sync.hostChanged(to: SlideZoom(), local: doubled, at: time(1500)) == .show(SlideZoom()))
    }

    @Test func showsTheWholeSlideWithoutAHostZoom() {
        var sync = RemoteZoomSync()
        _ = sync.localChanged(to: doubled, at: time(0))
        // Another presentation or a reconnect: also during a gesture.
        #expect(sync.hostChanged(to: nil, local: doubled, at: time(10)) == .show(SlideZoom()))
        #expect(sync.hostChanged(to: nil, local: SlideZoom(), at: time(20)) == .none)
        // The next host zoom is shown at once.
        #expect(sync.hostChanged(to: tripled, local: SlideZoom(), at: time(30)) == .show(tripled))
    }

    @Test func requestsLargerImagesInWholeSteps() {
        #expect(RemoteZoomSync.imageScale(for: SlideZoom()) == 1)
        #expect(RemoteZoomSync.imageScale(for: SlideZoom(scale: 1.25, origin: .zero)) == 2)
        #expect(RemoteZoomSync.imageScale(for: SlideZoom(scale: 2.5, origin: .zero)) == 3)
        #expect(RemoteZoomSync.imageScale(for: SlideZoom(scale: 5, origin: .zero)) == 5)
    }

    @Test func limitsTheZoomedImageSize() {
        let area = CGSize(width: 1600, height: 1200)
        #expect(RemoteZoomSync.zoomedImageSize(area, imageScale: 1) == area)
        #expect(RemoteZoomSync.zoomedImageSize(area, imageScale: 2) == CGSize(width: 3200, height: 2400))
        #expect(RemoteZoomSync.zoomedImageSize(area, imageScale: 5) == CGSize(width: 4096, height: 3072))
        // An area already larger than the limit stays as it is.
        let large = CGSize(width: 5000, height: 2000)
        #expect(RemoteZoomSync.zoomedImageSize(large, imageScale: 3) == large)
    }
}
