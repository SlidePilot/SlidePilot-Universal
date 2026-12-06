import Observation
import SlidePilotCore
import SlidePilotRendering
import SwiftUI

/// The navigator's field and its text search (LAY-06, #169). The session keeps it, so a
/// search outlives the compact sheet, which closes whenever a slide is chosen.
///
/// The rules of the field are `NavigatorFieldState` (Core). This class only reads the slide
/// text, searches it and asks for the keyboard. Reading and searching run off the main actor,
/// each in a task of the navigator view: typing, a reload or the navigator going away cancels
/// them. A finished search also runs again for newer text, in case typing did not (#354).
@Observable
final class NavigatorSearch {
    /// The text, the last search's matches and the highlighted match.
    var field = NavigatorFieldState<FrameSource>()
    /// Set by Search Slides; the navigator puts the keyboard into its field and clears it,
    /// also when it only appears because of it (the iPad sheet).
    var isFocusRequested = false
    /// Which navigator's field has the keyboard, for the key and command rules (`TextInput`).
    /// Set by the navigator from its focus state; the sidebar and the sheet can both exist for
    /// a moment when an iPad window changes its width, so each clears only its own.
    var focusedField: NavigatorPresentation?

    var isFieldFocused: Bool {
        focusedField != nil
    }
    /// Counts up whenever the navigator is done with its field; the presenter then takes the
    /// keyboard, so the slide keys work again (LAY-06, NAV-01).
    private(set) var keyboardHandBacks = 0

    /// What `texts` was read from; a search waits until it is the open PDF's.
    private(set) var textSource: FrameSource?
    /// The text of every page, read when the first search is typed.
    @ObservationIgnored private var texts: [String] = []

    /// Whether the field holds a search, not a page number: ↓ and ↑ then step through its
    /// matches and Esc clears it first (LAY-06).
    func holdsSearch(in session: PresentationSession) -> Bool {
        field.query(in: NavigatorDeck(session)).searchText != nil
    }

    /// Gives the keyboard back to the slides.
    func handKeyboardBack() {
        keyboardHandBacks += 1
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
    /// Then again for the field's newest text while that has no matches yet: on the Mac the
    /// navigator's search task sometimes was not restarted for a keystroke that came while the
    /// search of the one before ran, and the field kept stale matches (#354).
    func search(_ query: String, in session: PresentationSession) async {
        var query = query
        while true {
            let source = FrameSource(session)
            guard textSource == source,
                  let found = await SlideTextSearch.matches(of: query, in: texts, frames: session.frames),
                  !Task.isCancelled, source == FrameSource(session)
            else { return }
            field.apply(found: found, for: query, in: NavigatorDeck(session))
            guard let pending = field.pendingSearch(in: NavigatorDeck(session)) else { return }
            query = pending
        }
    }

    /// Highlights the next (`forward`) or previous match and tells VoiceOver which slide it
    /// is, as the keyboard stays in the field.
    @discardableResult
    func step(forward: Bool, in session: PresentationSession) -> NavigatorFieldState<FrameSource>.Step {
        let step = field.step(forward: forward, in: NavigatorDeck(session))
        if case .highlighted(let page) = step {
            let counter = SlideCounter(page: page, pageCount: session.position.pageCount, numbers: session.slideNumbers)
            AccessibilityNotification.Announcement(counter.slideString).post()
        }
        return step
    }
}

extension NavigatorDeck<FrameSource> {
    /// The open PDF of `session` and the slide on screen.
    init(_ session: PresentationSession) {
        self.init(
            pageCount: session.cache.info.pageCount,
            labels: session.pageLabels,
            currentPage: session.currentPage,
            source: FrameSource(session)
        )
    }
}
