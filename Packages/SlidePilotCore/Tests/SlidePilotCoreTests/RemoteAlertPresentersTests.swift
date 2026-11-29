import SlidePilotCore
import Testing

@Suite("Remote alert presenters (REM-02)")
struct RemoteAlertPresentersTests {
    @Test("Without a view the fallback shows the alerts")
    func fallbackWithoutViews() {
        let presenters = RemoteAlertPresenters<Int>()
        #expect(presenters.presenter(fallbackIsAvailable: true) == .fallback)
    }

    @Test("Nobody shows the alerts without a view and without the fallback")
    func nobodyInTheBackground() {
        let presenters = RemoteAlertPresenters<Int>()
        #expect(presenters.presenter(fallbackIsAvailable: false) == nil)
    }

    @Test("A view comes before the fallback, so a code never shows twice")
    func viewBeforeFallback() {
        var presenters = RemoteAlertPresenters<Int>()
        presenters.viewAppeared(1)
        #expect(presenters.presenter(fallbackIsAvailable: true) == .view(1))
        #expect(presenters.presenter(fallbackIsAvailable: false) == .view(1))
    }

    @Test("The view that appeared last shows the alerts")
    func lastViewShows() {
        var presenters = RemoteAlertPresenters<Int>()
        presenters.viewAppeared(1)
        presenters.viewAppeared(2)
        #expect(presenters.presenter(fallbackIsAvailable: true) == .view(2))
        presenters.viewWentAway(2)
        #expect(presenters.presenter(fallbackIsAvailable: true) == .view(1))
    }

    @Test("A view that appears again moves to the front and is listed once")
    func appearingAgain() {
        var presenters = RemoteAlertPresenters<Int>()
        presenters.viewAppeared(1)
        presenters.viewAppeared(2)
        presenters.viewAppeared(1)
        #expect(presenters.views == [2, 1])
        #expect(presenters.presenter(fallbackIsAvailable: true) == .view(1))
    }

    @Test("The fallback takes over when the last view goes away")
    func fallbackAfterLastView() {
        var presenters = RemoteAlertPresenters<Int>()
        presenters.viewAppeared(1)
        presenters.viewWentAway(1)
        presenters.viewWentAway(1)
        #expect(presenters.views.isEmpty)
        #expect(presenters.presenter(fallbackIsAvailable: true) == .fallback)
        #expect(presenters.presenter(fallbackIsAvailable: false) == nil)
    }
}
