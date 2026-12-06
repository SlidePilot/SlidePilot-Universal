import Observation
import SlidePilotCore
import SlidePilotRendering
import SwiftUI

/// The navigator's field and its text search (LAY-06, #169). The session keeps it, so a
/// search outlives the compact sheet, which closes whenever a slide is chosen.
///
/// Reading the slide text and searching it run off the main actor, each in a task of the
/// navigator view: typing, a reload or the navigator going away cancels them.
@Observable
final class NavigatorSearch {
    struct Result: Equatable {
        let query: String
        /// The PDF version and split position the matches were found in.
        let source: FrameSource
        let matches: SlideSearchMatches
    }

    /// What the field holds: a page number or label, or text to search for.
    var text = ""
    /// The last search that finished. It stays while the next one runs, so the thumbnails
    /// do not flash at every typed letter.
    private(set) var result: Result?
    /// The match that Return shows, with a lighter frame in the navigator.
    private var highlight: Int?
    /// Set by Search Slides; the navigator puts the keyboard into its field and clears it,
    /// also when it only appears because of it (the iPad sheet).
    var isFocusRequested = false
    /// Counts up whenever the navigator is done with its field; the presenter then takes the
    /// keyboard, so the slide keys work again (LAY-06, NAV-01).
    private(set) var keyboardHandBacks = 0

    /// What `texts` was read from; a search waits until it is the open PDF's.
    private(set) var textSource: FrameSource?
    /// The text of every page, read when the first search is typed.
    @ObservationIgnored private var texts: [String] = []

    func query(in session: PresentationSession) -> NavigatorQuery {
        NavigatorQuery(text, pageCount: session.cache.info.pageCount, labels: session.pageLabels)
    }

    /// The matches to show for the field's search; `nil` for a page number, and while the
    /// first search, or the first after a reload or a new split position, runs. While the
    /// next search runs, the matches of the one before stay.
    func matches(in session: PresentationSession) -> SlideSearchMatches? {
        guard query(in: session).searchText != nil, let result, result.source == FrameSource(session) else { return nil }
        return result.matches
    }

    /// Whether the matches are those of the text in the field, not of the search before.
    func isUpToDate(in session: PresentationSession) -> Bool {
        guard let text = query(in: session).searchText, let result else { return false }
        return result.query == text && result.source == FrameSource(session)
    }

    /// The match that Return shows, if the field holds a search that found it.
    func highlightedMatch(in session: PresentationSession) -> Int? {
        isUpToDate(in: session) ? highlight : nil
    }

    /// Gives the keyboard back to the slides.
    func handKeyboardBack() {
        keyboardHandBacks += 1
    }

    /// Forgets the last search once the field holds none, so a new one never shows the
    /// matches or the count of an earlier one while it runs.
    func clearResult() {
        result = nil
        highlight = nil
    }

    /// Reads the slide text of the open PDF, unless it was already read. Does not depend on
    /// what is typed, so typing does not start it over.
    func readText(of session: PresentationSession) async {
        let source = FrameSource(session)
        guard textSource != source,
              let pages = await SlideText.pages(of: session.data, notesPosition: source.notesPosition),
              !Task.isCancelled, source == FrameSource(session)
        else { return }
        texts = pages
        textSource = source
    }

    /// Searches the slide text for `query`; nothing until the text of the open PDF is read.
    func search(_ query: String, in session: PresentationSession) async {
        let source = FrameSource(session)
        guard textSource == source,
              let found = await SlideTextSearch.matches(of: query, in: texts, frames: session.frames),
              !Task.isCancelled, source == FrameSource(session)
        else { return }
        let matches = SlideSearchMatches(pages: found)
        // A new search starts after the slide on screen, so Return always goes somewhere new;
        // the same search found again (after a reload, or once the frames are known) keeps
        // its match where it still is one.
        if result?.query != query || !(highlight.map { matches.pages.contains($0) } ?? false) {
            highlight = matches.next(after: session.currentPage)
        }
        result = Result(query: query, source: source, matches: matches)
    }

    /// Readies the match after the slide on screen, so Return goes on from there.
    func currentPageDidChange(in session: PresentationSession) {
        guard isUpToDate(in: session), let matches = result?.matches else { return }
        highlight = matches.next(after: session.currentPage)
    }

    /// Highlights the next (`forward`) or previous match and tells VoiceOver which slide it
    /// is, as the keyboard stays in the field. `false` if the field holds no search with matches.
    @discardableResult
    func step(forward: Bool, in session: PresentationSession) -> Bool {
        guard isUpToDate(in: session), let matches = result?.matches, !matches.isEmpty else { return false }
        let from = highlight ?? session.currentPage
        highlight = forward ? matches.next(after: from) : matches.previous(before: from)
        if let highlight {
            let counter = SlideCounter(page: highlight, pageCount: session.position.pageCount, numbers: session.slideNumbers)
            AccessibilityNotification.Announcement(counter.slideString).post()
        }
        return true
    }

    /// Whether Next Match and Previous Match have something to do.
    func canStep(in session: PresentationSession) -> Bool {
        isUpToDate(in: session) && result?.matches.isEmpty == false
    }
}

/// Search Slides, Next Match and Previous Match in the View menu, with the system's Find,
/// Find Next and Find Previous shortcuts (#169); the app's Edit menu has no Find items.
/// Search Slides opens the navigator and puts the keyboard into its field. The other two
/// move the highlight; Return in the field shows the slide.
struct NavigatorSearchMenuItems: View {
    @FocusedValue(\.slideNavigator) private var presenter
    @FocusedValue(\.navigatorMatches) private var session

    var body: some View {
        Button("Search Slides…") {
            guard let presenter else { return }
            presenter.isNavigatorDisplayed = true
            presenter.navigatorSearch.isFocusRequested = true
        }
        .keyboardShortcut("f")
        // The navigator is locked in draw mode (DRAW-05).
        .disabled(presenter == nil || presenter?.drawing.isActive == true)

        Button("Next Match") {
            guard let session else { return }
            session.navigatorSearch.step(forward: true, in: session)
        }
        .keyboardShortcut("g")
        .disabled(session == nil)

        Button("Previous Match") {
            guard let session else { return }
            session.navigatorSearch.step(forward: false, in: session)
        }
        .keyboardShortcut("g", modifiers: [.command, .shift])
        .disabled(session == nil)
    }
}
