#if os(iOS)
import GameController
#endif
import SlidePilotCore
import SlidePilotRendering
import SwiftUI

/// Where the navigator is shown (LAY-06).
enum NavigatorPresentation {
    /// The sidebar of the split view, next to the slides.
    case sidebar
    /// The sheet on compact width or height. It covers the slides, so choosing a slide closes it.
    case sheet
}

/// Thumbnails of all slides with a page-number field (LAY-06), or the PDF's outline
/// (LAY-12). The current slide has a frame; choosing a thumbnail shows that slide. A number
/// typed in the field highlights a thumbnail and Return jumps to it. Other text searches the
/// slides and shows only the matches (#169); ↓ and ↑ highlight the next and previous match.
/// What Return, Esc, the arrows and a page change do to the field is `NavigatorFieldState`
/// (Core); where the thumbnails scroll is `NavigatorScrollRule` (Core).
struct SlideNavigator: View {
    let session: PresentationSession
    let presentation: NavigatorPresentation

    /// The space between the navigator's edges and the field, the list's thumbnails and the grid.
    static let margin: CGFloat = 16
    /// The space between the grid's thumbnails.
    static let gridSpacing: CGFloat = 12

    @AppStorage(NavigatorStyle.storageKey) private var style = NavigatorStyle.list
    /// The width of the thumbnails, measured inside the scroll view (a legacy scroll bar on the
    /// Mac takes room), for the grid's columns and the scroll position.
    @State private var width: CGFloat = 0
    @ScaledMetric(relativeTo: .caption) private var minimumItemWidth = 140.0
    @FocusState private var isPageFieldFocused: Bool
    /// Return on a search takes the keyboard back into the field (iPad, hardware keyboard).
    @State private var fieldFocusRequests = 0
    @State private var fieldSelection: TextSelection?
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    private var pageCount: Int { session.cache.info.pageCount }

    /// The PDF's bookmarks for the contents (LAY-12); empty if it has none.
    private var outline: DocumentOutline { session.cache.info.outline }

    /// The stored style, or the list for the contents of a PDF without an outline.
    private var shownStyle: NavigatorStyle { style.shown(hasOutline: !outline.isEmpty) }

    /// The space around a row: vertically what the system's sidebar list (Mac, iPad) and
    /// plain list (sheet) give their rows. Horizontally the margin everywhere; the iPad
    /// sidebar list's deeper inset only made the thumbnails smaller.
    private func rowInsets(for style: NavigatorStyle) -> EdgeInsets {
        // The grid has its own spacing.
        guard style == .list else { return EdgeInsets() }
        #if os(macOS)
        let vertical: CGFloat = 4
        #else
        let vertical: CGFloat = presentation == .sheet ? 15 : 11
        #endif
        return EdgeInsets(top: vertical, leading: Self.margin, bottom: vertical, trailing: Self.margin)
    }

    var body: some View {
        @Bindable var search = session.navigatorSearch
        let deck = NavigatorDeck(session)
        let query = search.field.query(in: deck)
        let matches = search.field.matches(in: deck)
        let highlighted = search.field.highlightedPage(in: deck)
        Group {
            // A search lists its matches, also when the contents were shown, and a typed
            // page number shows its highlight in the thumbnails.
            if shownStyle == .contents, query == .none {
                NavigatorOutline(session: session, outline: outline) { choose($0) }
            } else {
                thumbnails(
                    style: shownStyle == .contents ? .list : shownStyle,
                    query: query,
                    matches: matches,
                    highlighted: highlighted
                )
            }
        }
        // Typing a letter or digit in the thumbnails moves it to the page field, so a number
        // or a search can be typed wherever the keyboard is in the navigator. The contents
        // never take the keyboard (see `NavigatorOutline`).
        .onKeyPress(phases: .down) { press in
            guard press.modifiers.subtracting(.shift).isEmpty,
                  let character = press.characters.first,
                  press.characters.count == 1,
                  NavigatorPageField.startsInput(character)
            else { return .ignored }
            search.field.text = press.characters
            isPageFieldFocused = true
            return .handled
        }
        .onChange(of: session.currentPage, initial: true) {
            search.field.currentPageDidChange(in: NavigatorDeck(session))
        }
        .onChange(of: query.searchText == nil) { _, hasNoSearch in
            if hasNoSearch {
                search.field.searchDidEnd()
            }
        }
        // Off the main actor: reading the slide text, once per PDF version and split
        // position, and searching it. A reload or closing the navigator cancels both; a new
        // keystroke cancels the search, not the reading.
        .task(id: TextRequest(source: deck.source, isSearching: query.searchText != nil)) {
            guard query.searchText != nil else { return }
            await search.readText(of: session)
        }
        .task(id: SearchRequest(text: query.searchText, textSource: search.textSource, frames: session.frames)) {
            guard let text = query.searchText else { return }
            await search.search(text, in: session)
        }
        .modifier(PageNumberField(
            text: $search.field.text,
            selection: $fieldSelection,
            isFocused: $isPageFieldFocused,
            hasOutline: !outline.isEmpty,
            count: matches.flatMap { $0.isEmpty ? nil : $0.pages.count },
            status: searchStatus(query: query, matches: matches, highlighted: highlighted),
            onClose: hasCloseButton ? { session.isNavigatorDisplayed = false } : nil,
            onSubmit: submit,
            // Esc in the field follows the window's key rules: a break ends first, then the
            // search is cleared, then the navigator closes.
            onEscape: { session.handleKey(.escape, in: presentation == .sheet ? .navigatorSheet : .presenter) },
            onStep: { search.step(forward: $0, in: session) != .ignored }
        ))
        .modifier(NavigatorFieldFocus(
            session: session,
            isFocused: $isPageFieldFocused,
            selection: $fieldSelection,
            focusRequests: fieldFocusRequests
        ))
        // For the key and command rules (`TextInput`).
        .onChange(of: isPageFieldFocused, initial: true) { _, isFocused in
            setFieldFocus(isFocused)
        }
        .onDisappear { setFieldFocus(false) }
        .focusedSceneValue(\.navigatorMatches, canStepMatches ? session : nil)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Slide Navigator"))
    }

    /// Tells the key rules whether this navigator's field has the keyboard, without clearing
    /// another navigator's.
    private func setFieldFocus(_ isFocused: Bool) {
        if isFocused {
            session.navigatorSearch.focusedField = presentation
        } else if session.navigatorSearch.focusedField == presentation {
            session.navigatorSearch.focusedField = nil
        }
    }

    private func thumbnails(
        style: NavigatorStyle,
        query: NavigatorQuery,
        matches: SlideSearchMatches?,
        highlighted: Int?
    ) -> some View {
        let columns = NavigatorGrid.columns(width: width - 2 * Self.margin, minimumItemWidth: minimumItemWidth, spacing: Self.gridSpacing)
        return ScrollViewReader { proxy in
            // A lazy stack, not a `List`: a list guesses the height of rows it has not laid
            // out yet (on the Mac far too low for thumbnails), so a scroll to a distant slide
            // stops short of it. The stack takes the height from the rows it has laid out, and
            // one scroll lands on the slide. No selection either: the current slide has a
            // frame around its thumbnail, and the arrow keys reach the presenter, which
            // changes the slide.
            ScrollView {
                NavigatorThumbnails(style: style, pages: pages(for: query, matches: matches), columns: columns) { page in
                    Button {
                        choose(page)
                    } label: {
                        ThumbnailRow(
                            cache: session.cache,
                            drawings: session.drawing.drawings,
                            region: session.audienceRegion,
                            style: style,
                            page: page,
                            pageCount: pageCount,
                            numbers: session.slideNumbers,
                            isCurrent: page == session.currentPage,
                            isHighlighted: page == highlighted && page != session.currentPage
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(rowInsets(for: style))
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            }
            .overlay {
                if let text = query.searchText {
                    if let matches {
                        if matches.isEmpty, session.navigatorSearch.field.isUpToDate(in: NavigatorDeck(session)) {
                            ContentUnavailableView.search(text: text)
                        }
                    } else {
                        // Only while the slide text is read for the first search.
                        ProgressView()
                            .accessibilityLabel(Text("Searching"))
                    }
                }
            }
            .modifier(NavigatorScrolling(proxy: proxy, state: NavigatorScrollState(
                style: style,
                columns: columns,
                width: width,
                currentPage: session.currentPage,
                highlightedPage: highlighted,
                isSearching: query.searchText != nil,
                isDisplayed: session.isNavigatorDisplayed
            )))
        }
    }

    /// What VoiceOver reads as the field's value during a search: the number of matches and
    /// the slide that Return shows.
    private func searchStatus(query: NavigatorQuery, matches: SlideSearchMatches?, highlighted: Int?) -> Text? {
        guard query.searchText != nil else { return nil }
        guard let matches else { return Text("Searching") }
        guard !matches.isEmpty else { return Text("No Matches") }
        let count = Text("\(matches.pages.count) matches")
        guard let highlighted else { return count }
        let slide = SlideCounter(page: highlighted, pageCount: pageCount, numbers: session.slideNumbers).slideText
        return Text("\(count), \(slide)")
    }

    /// All pages, or only the matches of a search (#169).
    private func pages(for query: NavigatorQuery, matches: SlideSearchMatches?) -> [Int] {
        query.searchText == nil ? Array(0..<pageCount) : matches?.pages ?? []
    }

    /// Whether Next Match and Previous Match have something to do.
    private var canStepMatches: Bool {
        session.isNavigatorDisplayed && session.navigatorSearch.field.canStep(in: NavigatorDeck(session))
    }

    /// Whether the sheet shows a Close button: at compact height it covers the screen
    /// without a drag indicator, and a swipe down is not discoverable.
    private var hasCloseButton: Bool {
        #if os(iOS)
        presentation == .sheet && verticalSizeClass == .compact
        #else
        false
        #endif
    }

    /// Return in the field. Reads the field now: on the Mac the field keeps the submit action
    /// of the last keystroke, from before the search finished.
    private func submit() {
        let search = session.navigatorSearch
        switch search.field.submit(in: NavigatorDeck(session)) {
        case nil:
            break
        case .page(let page):
            choose(page, handsKeyboardBack: false)
            #if os(iOS)
            // The field gave up the keyboard; the slide keys work again.
            search.handKeyboardBack()
            #endif
        case .match(let page) where keepsFieldFocus:
            // Only one of the field and the slides asks for the keyboard.
            choose(page, handsKeyboardBack: false)
            fieldFocusRequests += 1
        case .match(let page):
            choose(page)
        }
    }

    private func choose(_ page: Int, handsKeyboardBack: Bool = true) {
        session.showPage(page)
        if presentation == .sheet {
            session.isNavigatorDisplayed = false
        }
        #if os(iOS)
        // A tapped thumbnail or entry does not take the keyboard: the slides get it, unless
        // the field has it.
        if handsKeyboardBack, !isPageFieldFocused {
            session.navigatorSearch.handKeyboardBack()
        }
        #endif
    }

    /// On iPad the field gives up the keyboard after Return; with a hardware keyboard it
    /// takes it back, so Return again goes on to the next match (LAY-06). Not with the
    /// on-screen keyboard, which would hide and show again. The Mac field keeps it anyway.
    private var keepsFieldFocus: Bool {
        #if os(iOS)
        presentation == .sidebar && GCKeyboard.coalesced != nil
        #else
        false
        #endif
    }
}

/// Scrolls the thumbnails as `NavigatorScrollRule` says. Applied inside the thumbnails, so
/// they count as appearing whenever they replace the contents.
private struct NavigatorScrolling: ViewModifier {
    let proxy: ScrollViewProxy
    let state: NavigatorScrollState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The state of the last scroll decision; `nil` until the thumbnails appeared.
    @State private var lastState: NavigatorScrollState?
    /// A scroll that waits until the rows are laid out; a newer one replaces it.
    @State private var waitingScroll: WaitingScroll?

    private struct WaitingScroll: Equatable {
        let id: Int
        let page: Int
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: state, initial: true) { _, state in
                let scrolls = NavigatorScrollRule.scrolls(from: lastState, to: state)
                lastState = state
                for scroll in scrolls {
                    if scroll.waitsForLayout {
                        waitingScroll = WaitingScroll(id: (waitingScroll?.id ?? 0) + 1, page: scroll.page)
                    } else if scroll.isAnimated {
                        withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(scroll.page) }
                    } else {
                        proxy.scrollTo(scroll.page)
                    }
                }
            }
            .task(id: waitingScroll) {
                guard let waitingScroll else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                proxy.scrollTo(waitingScroll.page)
            }
    }
}

/// What the slide text is read for: a PDF version and split position, once a search is typed.
private struct TextRequest: Equatable {
    let source: FrameSource
    let isSearching: Bool
}

/// What a search depends on: the text, the slide text it searches, and the frames whose
/// build steps count once.
private struct SearchRequest: Equatable {
    let text: String?
    let textSource: FrameSource?
    let frames: DeckFrames
}
