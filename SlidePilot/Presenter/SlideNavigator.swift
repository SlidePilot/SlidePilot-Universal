#if os(iOS)
import GameController
#endif
import SlidePilotCore
import SlidePilotRendering
import SwiftUI

extension FocusedValues {
    /// The session of the focused presenter window, for Show Navigator (LAY-06).
    @Entry var slideNavigator: PresentationSession?
    /// The session whose open navigator has search matches to step through, for Next Match
    /// and Previous Match (#169). Menu items do not follow the search themselves, so the
    /// navigator sets this whenever that changes.
    @Entry var navigatorMatches: PresentationSession?
}

/// The presenter with the slide navigator as the sidebar of a split view (LAY-06), or as a
/// sheet on compact width or height (iPhone, narrow iPad window). The system provides
/// resizing. **O**, Esc, the menu and the sidebar or navigator button all drive
/// `session.isNavigatorDisplayed`.
///
/// `slidesChrome` (the clock) and `chrome` (the toolbar items) go on the slides column, so
/// the sidebar keeps the full window height on the Mac. On iPad the document browser's launch
/// scene (REM-07) makes the split view's column bars the document's only bar, so the items
/// and the system sidebar button go there too.
struct SlideNavigatorSplitView<Detail: View, SlidesChrome: ViewModifier, Chrome: ViewModifier>: View {
    let session: PresentationSession
    let slidesChrome: SlidesChrome
    let chrome: Chrome
    @ViewBuilder let detail: Detail
    @ScaledMetric(relativeTo: .body) private var sidebarWidth = 180.0

    /// Set outside the split view (`presenterToolbarRules(_:)`): its columns report their
    /// own, narrower size classes.
    @Environment(\.presenterToolbarRules) private var rules

    #if os(iOS)
    /// Compact width or height (`PresenterSize.showsNavigatorAsSheet`): a sidebar in a large
    /// iPhone in landscape leaves the slides column too small to read the slides. It also
    /// keeps a phone on the sheet in both orientations, so rotating it neither swaps the
    /// presentation nor changes the stored navigator setting. (The iPhone Duo's inner display
    /// is regular both ways and keeps the sidebar.)
    private var usesSheet: Bool {
        rules.showsNavigatorAsSheet
    }
    #endif

    var body: some View {
        #if os(macOS)
        splitView(detail: detail.modifier(slidesChrome).modifier(chrome))
        #else
        Group {
            if usesSheet {
                compactView
            } else {
                splitView(detail: detail.modifier(slidesChrome).modifier(chrome))
            }
        }
        // An open sidebar must not turn into a sheet that appears unasked when an iPad
        // window gets narrow. A rotating iPhone stays on the sheet and never gets here.
        .onChange(of: usesSheet) { _, usesSheet in
            if usesSheet {
                session.isNavigatorDisplayed = false
            }
        }
        // Set from the start: a stored open navigator never opens the sheet, and the sheet
        // is not stored (SET-02).
        .onChange(of: usesSheet, initial: true) { _, usesSheet in
            session.navigatorUsesSheet = usesSheet
        }
        #endif
    }

    #if os(iOS)
    /// On compact width (iPhone, narrow iPad window) a split view collapses into a stack with
    /// the navigator below the slides. iOS 26 pops a stack with a swipe anywhere on the
    /// content, which took over the swipe to the previous slide (NAV-01). So the slides are
    /// the only level here and the navigator is a sheet over them. Also used on compact
    /// height (see `usesSheet`).
    private var compactView: some View {
        NavigationStack {
            detail
                .modifier(slidesChrome)
                .modifier(chrome)
                .toolbar {
                    // Hidden in draw mode, like the sidebar button (DRAW-05).
                    if rules.isShown(.navigator) {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Show Navigator", systemImage: "rectangle.grid.1x2") {
                                session.isNavigatorDisplayed = true
                            }
                            .help(Text("Show the slide navigator"))
                        }
                    }
                }
        }
        .sheet(isPresented: sheetBinding) {
            // No bar of its own: the document scene puts its back button into every bar,
            // and in the sheet that button only closes the sheet. Swipe down closes it.
            SlideNavigator(session: session, closesOnSelection: true)
                .padding(.top)
                // A sheet is its own presentation: the presenter's keys don't reach it, so
                // Esc and the clicker keys are handled here too (LAY-06, NAV-01).
                .breakEndKeys(session)
                .navigatorEscapeKey(session)
                .slideChangeKeys(session)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .focusedSceneValue(\.slideNavigator, session)
        .modifier(KeyboardHandBack(session: session))
    }

    private var sheetBinding: Binding<Bool> {
        Binding {
            session.isNavigatorDisplayed && !session.drawing.isActive
        } set: {
            // The sheet also goes away when an iPad window gets wide and the sidebar takes
            // over; that must not close (and save closed) the navigator.
            guard usesSheet else { return }
            session.isNavigatorDisplayed = $0
        }
    }
    #endif

    private func splitView(detail: some View) -> some View {
        NavigationSplitView(columnVisibility: visibility) {
            SlideNavigator(session: session, closesOnSelection: false)
                #if os(macOS)
                // `PresenterToolbar` has its own sidebar button at the leading end: the
                // system's lands in the overflow menu while the sidebar is closed. Like the
                // iPad, the Mac takes this only from the sidebar column.
                .toolbar(removing: .sidebarToggle)
                #else
                // Layout changes are locked in draw mode (DRAW-05). The iPad takes this only
                // from the sidebar column.
                .toolbar(removing: rules.isShown(.navigator) ? nil : .sidebarToggle)
                #endif
                // 180 pt by default, resizable up to several grid columns (LAY-06, LAY-11).
                // Wider at larger text sizes, so the contents' titles keep whole words. Last
                // in the chain: a toolbar modifier outside it makes both platforms ignore
                // these widths.
                .navigationSplitViewColumnWidth(min: 120, ideal: min(sidebarWidth, 800), max: 800)
        } detail: {
            detail
                // A wide navigator leaves the slides readable, e.g. on an upright iPad.
                .navigationSplitViewColumnWidth(min: 400, ideal: 700)
        }
        // The slides make room for the navigator instead of being covered.
        .navigationSplitViewStyle(.balanced)
        .focusedSceneValue(\.slideNavigator, session)
        .modifier(KeyboardHandBack(session: session))
    }

    private var visibility: Binding<NavigationSplitViewVisibility> {
        Binding {
            session.isNavigatorDisplayed ? .all : .detailOnly
        } set: {
            // Layout changes are locked in draw mode (DRAW-05).
            guard !session.drawing.isActive else { return }
            session.isNavigatorDisplayed = $0 != .detailOnly
        }
    }
}

/// A closed navigator gives the keyboard back to the slides, wherever it was (LAY-06). On
/// iPad and iPhone only: nothing would have it then. On the Mac the window takes the slide
/// keys once the field is hidden, while focusing the slides from there hands the keyboard
/// on to the notes, which then count as edited (NOTES-04).
private struct KeyboardHandBack: ViewModifier {
    let session: PresentationSession

    func body(content: Content) -> some View {
        #if os(iOS)
        content.onChange(of: session.isNavigatorDisplayed) { _, isDisplayed in
            if !isDisplayed {
                session.navigatorSearch.handKeyboardBack()
            }
        }
        #else
        content
        #endif
    }
}

extension View {
    /// Esc clears a search or closes the navigator (LAY-06). Apply it outside the view that
    /// takes the keyboard in the presenter, so Esc arrives wherever the focus is. The page
    /// field handles Esc itself, before this, with the same rule.
    func navigatorEscapeKey(_ session: PresentationSession) -> some View {
        onKeyPress(.escape) {
            guard session.isNavigatorDisplayed, !session.notes.isEditing else { return .ignored }
            session.navigatorEscape()
            return .handled
        }
    }
}

extension PresentationSession {
    /// Esc while the navigator is open: a break ends first (CUR-04), then a search is
    /// cleared, as a search field does, then the navigator closes.
    func navigatorEscape() {
        guard !endBreak() else { return }
        if navigatorSearch.query(in: self).searchText != nil {
            navigatorSearch.text = ""
        } else {
            isNavigatorDisplayed = false
        }
    }
}

/// Show Navigator in the View menu with the plain **O** (LAY-06).
struct NavigatorMenuItems: View {
    @FocusedValue(\.slideNavigator) private var session

    var body: some View {
        Toggle("Show Navigator", isOn: isOn)
            .plainKeyShortcut("o")
            // Layout changes are locked in draw mode (DRAW-05).
            .disabled(session == nil || session?.drawing.isActive == true)
    }

    private var isOn: Binding<Bool> {
        Binding {
            session?.isNavigatorDisplayed ?? false
        } set: {
            session?.isNavigatorDisplayed = $0
        }
    }
}

/// Thumbnails of all slides with a page-number field (LAY-06), or the PDF's outline
/// (LAY-12). The current slide has a frame; choosing a thumbnail shows that slide. A number
/// typed in the field highlights a thumbnail and Return jumps to it. Other text searches the
/// slides and shows only the matches (#169); ↓ and ↑ highlight the next and previous match.
struct SlideNavigator: View {
    let session: PresentationSession
    /// In the compact sheet the navigator covers the slides, so choosing one closes it.
    /// Also tells the sheet from the sidebar for the row insets.
    let closesOnSelection: Bool

    @AppStorage(NavigatorStyle.storageKey) private var style = NavigatorStyle.list
    @State private var columns = 1
    @State private var width: CGFloat = 0
    @FocusState private var isPageFieldFocused: Bool
    /// Return on a search takes the keyboard back into the field (iPad, hardware keyboard).
    @State private var fieldFocusRequests = 0
    @State private var fieldSelection: TextSelection?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    private var pageCount: Int { session.cache.info.pageCount }

    /// The PDF's bookmarks for the contents (LAY-12); empty if it has none.
    private var outline: DocumentOutline { session.cache.info.outline }

    /// The stored style, or the list for the contents of a PDF without an outline.
    private var shownStyle: NavigatorStyle { style.shown(hasOutline: !outline.isEmpty) }

    /// The space around a row: vertically what the system's sidebar list (Mac, iPad) and
    /// plain list (sheet) give their rows. Horizontally the page field's and the grid's
    /// margin everywhere; the iPad sidebar list's deeper inset only made the thumbnails smaller.
    private func rowInsets(for style: NavigatorStyle) -> EdgeInsets {
        // The grid has its own spacing.
        guard style == .list else { return EdgeInsets() }
        #if os(macOS)
        let vertical: CGFloat = 4
        #else
        let vertical: CGFloat = closesOnSelection ? 15 : 11
        #endif
        return EdgeInsets(top: vertical, leading: 16, bottom: vertical, trailing: 16)
    }

    var body: some View {
        @Bindable var search = session.navigatorSearch
        let query = search.query(in: session)
        let matches = search.matches(in: session)
        let highlighted = highlightedPage(for: query)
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
            search.text = press.characters
            isPageFieldFocused = true
            return .handled
        }
        .onChange(of: session.currentPage, initial: true) {
            if search.query(in: session).searchText == nil {
                // A page change replaces a half-typed number.
                search.text = ""
            } else {
                // A search stays, and Return goes on to the next match.
                search.currentPageDidChange(in: session)
            }
        }
        // A new search never starts with the matches of an earlier one.
        .onChange(of: query.searchText == nil) { _, hasNoSearch in
            if hasNoSearch {
                search.clearResult()
            }
        }
        // Off the main actor: reading the slide text, once per PDF version and split
        // position, and searching it. A reload or closing the navigator cancels both; a new
        // keystroke cancels the search, not the reading.
        .task(id: TextRequest(source: FrameSource(session), isSearching: query.searchText != nil)) {
            guard query.searchText != nil else { return }
            await search.readText(of: session)
        }
        .task(id: SearchRequest(text: query.searchText, textSource: search.textSource, frames: session.frames)) {
            guard let text = query.searchText else { return }
            await search.search(text, in: session)
        }
        .modifier(PageNumberField(
            text: $search.text,
            selection: $fieldSelection,
            isFocused: $isPageFieldFocused,
            hasOutline: !outline.isEmpty,
            count: matches.flatMap { $0.isEmpty ? nil : $0.pages.count },
            status: searchStatus(query: query, matches: matches, highlighted: highlighted),
            onClose: hasCloseButton ? { session.isNavigatorDisplayed = false } : nil
        ) {
            submit()
        } onEscape: {
            session.navigatorEscape()
        } onStep: { forward in
            // While the field holds a search, the arrows never change the slide, also while
            // it runs or when it found nothing.
            search.step(forward: forward, in: session) || search.query(in: session).searchText != nil
        })
        .modifier(NavigatorFieldFocus(
            session: session,
            isFocused: $isPageFieldFocused,
            selection: $fieldSelection,
            focusRequests: fieldFocusRequests
        ))
        // Set only while focused, so it does not hide the notes editor's value.
        .focusedSceneValue(\.isEditingText, isPageFieldFocused ? true : nil)
        .focusedSceneValue(\.navigatorMatches, canStepMatches ? session : nil)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Slide Navigator"))
    }

    private func thumbnails(
        style: NavigatorStyle,
        query: NavigatorQuery,
        matches: SlideSearchMatches?,
        highlighted: Int?
    ) -> some View {
        ScrollViewReader { proxy in
            // A lazy stack, not a `List`: a list guesses the height of rows it has not laid
            // out yet (on the Mac far too low for thumbnails), so a scroll to a distant slide
            // stops short of it. The stack takes the height from the rows it has laid out, and
            // one scroll lands on the slide. No selection either: the current slide has a
            // frame around its thumbnail, and the arrow keys reach the presenter, which
            // changes the slide.
            ScrollView {
                NavigatorThumbnails(style: style, pages: pages(for: query, matches: matches), columns: $columns) { page in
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
            }
            .overlay {
                if let text = query.searchText {
                    if let matches {
                        if matches.isEmpty, session.navigatorSearch.isUpToDate(in: session) {
                            ContentUnavailableView.search(text: text)
                        }
                    } else {
                        // Only while the slide text is read for the first search.
                        ProgressView()
                            .accessibilityLabel(Text("Searching"))
                    }
                }
            }
            // The thumbnails move when their width or arrangement changes (LAY-11).
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onChange(of: NavigatorArrangement(style: style, columns: columns, width: width)) {
                proxy.scrollTo(session.currentPage)
            }
            .onChange(of: session.currentPage, initial: true) { _, page in
                proxy.scrollTo(page)
            }
            // Initially too: a page number typed in the contents shows the thumbnails.
            .onChange(of: highlighted, initial: true) { _, page in
                guard let page else { return }
                withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(page) }
            }
            // A cleared search shows all slides again, and the current one among them
            // (LAY-11); once they are laid out, so the scroll reaches it.
            .task(id: query.searchText == nil) {
                guard query.searchText == nil, highlighted == nil else { return }
                await Task.yield()
                proxy.scrollTo(session.currentPage)
            }
            // A closed sidebar does not scroll; show the current slide when it opens again.
            .onChange(of: session.isNavigatorDisplayed) { _, isDisplayed in
                guard isDisplayed else { return }
                proxy.scrollTo(session.currentPage)
            }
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

    /// Whether Next Match and Previous Match have something to do. Not in draw mode, which
    /// locks the navigator (DRAW-05).
    private var canStepMatches: Bool {
        session.isNavigatorDisplayed && !session.drawing.isActive && session.navigatorSearch.canStep(in: session)
    }

    /// The page that Return shows: the typed page, or the highlighted match.
    private func highlightedPage(for query: NavigatorQuery) -> Int? {
        switch query {
        case .none: nil
        case .page(let page): page
        case .text: session.navigatorSearch.highlightedMatch(in: session)
        }
    }

    /// Whether the sheet shows a Close button: at compact height it covers the screen
    /// without a drag indicator, and a swipe down is not discoverable.
    private var hasCloseButton: Bool {
        #if os(iOS)
        closesOnSelection && verticalSizeClass == .compact
        #else
        false
        #endif
    }

    /// Return in the field. Reads the field now: on the Mac the field keeps the submit action
    /// of the last keystroke, from before the search finished.
    private func submit() {
        let search = session.navigatorSearch
        let query = search.query(in: session)
        guard let page = highlightedPage(for: query) else { return }
        if query.searchText == nil {
            choose(page, handsKeyboardBack: false)
            // Cleared so the next number starts fresh.
            search.text = ""
            #if os(iOS)
            // The field gave up the keyboard; the slide keys work again.
            search.handKeyboardBack()
            #endif
        } else if keepsFieldFocus {
            // A search stays, and Return again shows the next match. Only one of the field
            // and the slides asks for the keyboard.
            choose(page, handsKeyboardBack: false)
            fieldFocusRequests += 1
        } else {
            choose(page)
        }
    }

    private func choose(_ page: Int, handsKeyboardBack: Bool = true) {
        session.showPage(page)
        if closesOnSelection {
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
        !closesOnSelection && GCKeyboard.coalesced != nil
        #else
        false
        #endif
    }
}

/// When the page field takes or gives up the keyboard (LAY-06).
private struct NavigatorFieldFocus: ViewModifier {
    let session: PresentationSession
    var isFocused: FocusState<Bool>.Binding
    @Binding var selection: TextSelection?
    /// Return on a search takes the keyboard back into the field (iPad, hardware keyboard).
    let focusRequests: Int

    func body(content: Content) -> some View {
        content
            #if os(macOS)
            // The page field takes the keyboard whenever the navigator opens, so a page number
            // can be typed right after O. Not on iPad, where it would bring up the on-screen
            // keyboard.
            .task(id: session.isNavigatorDisplayed) {
                guard session.isNavigatorDisplayed else { return }
                // Focus can only move once the field is in the window.
                await Task.yield()
                isFocused.wrappedValue = true
            }
            #else
            // A closed iPad sidebar stays in the window: its field must give up the keyboard,
            // or it keeps the arrow keys while it is hidden (LAY-06). On the Mac AppKit would
            // hand it to the next text view, the notes; the window takes the slide keys there.
            .onChange(of: session.isNavigatorDisplayed) { _, isDisplayed in
                if !isDisplayed {
                    isFocused.wrappedValue = false
                }
            }
            #endif
            // Search Slides (⌘F) puts the keyboard into the field, on iPad too, and selects its
            // text like a find field, so the next word replaces it.
            .task(id: session.navigatorSearch.isFocusRequested) {
                guard session.navigatorSearch.isFocusRequested else { return }
                await Task.yield()
                isFocused.wrappedValue = true
                let text = session.navigatorSearch.text
                selection = TextSelection(range: text.startIndex..<text.endIndex)
                session.navigatorSearch.isFocusRequested = false
            }
            #if os(iOS)
            // After the field has given up the keyboard on Return.
            .task(id: focusRequests) {
                guard focusRequests > 0 else { return }
                await Task.yield()
                guard !Task.isCancelled, session.isNavigatorDisplayed, !session.drawing.isActive else { return }
                isFocused.wrappedValue = true
            }
            #endif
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

/// What decides where the thumbnails are.
private struct NavigatorArrangement: Equatable {
    let style: NavigatorStyle
    let columns: Int
    let width: CGFloat
}

/// The page and search field above the thumbnails, with the list and grid switch (LAY-11),
/// and the number of matches below it while searching (#169).
///
/// Custom UI against ADR 0010, justified: a plain text field on both platforms instead of
/// the system search field, because the Mac sidebar's search field selects its text on
/// Return instead of submitting it (Return must jump to a page and step through matches),
/// and the iPad column bar that would hold `searchable` is hidden. So the magnifying glass
/// and the clear button that a search field has are added here; Esc clears a search like
/// in a search field. Whether to switch to the system field is open in #344.
private struct PageNumberField: ViewModifier {
    @Binding var text: String
    @Binding var selection: TextSelection?
    var isFocused: FocusState<Bool>.Binding
    /// Whether the switch offers the contents (LAY-12).
    let hasOutline: Bool
    /// The number of matches of a search that found any.
    let count: Int?
    /// VoiceOver's value of the field during a search.
    let status: Text?
    /// Closes the navigator from a sheet without a drag indicator; `nil` for no button.
    let onClose: (() -> Void)?
    let onSubmit: () -> Void
    let onEscape: () -> Void
    /// Down (`true`) or up highlights the next or previous match; `false` if there is no search.
    let onStep: (_ forward: Bool) -> Bool

    func body(content: Content) -> some View {
        // Above the thumbnails, not over them: the thumbnails never scroll under the field.
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    field
                        .modifier(NavigatorStyleSwitch(hasOutline: hasOutline))
                    // Next to the field: the sheet has no bar of its own (see `compactView`).
                    if let onClose {
                        Button(role: .close, action: onClose)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                            // A finger's hit area on the iPhone in landscape.
                            .controlSize(.large)
                            .accessibilityLabel(Text("Close Navigator"))
                            .help(Text("Close Navigator"))
                    }
                }
                if let count {
                    Text("\(count) matches")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
            content
        }
    }

    private var field: some View {
        // A capsule of Liquid Glass like the system's search fields in bars; a search
        // field itself is not used (see above).
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            // The prompt is short so it fits the default sidebar width in every language;
            // the label and hint tell VoiceOver that a page number works too.
            TextField("Page or Search", text: $text, selection: $selection, prompt: Text("Search"))
            .textFieldStyle(.plain)
            // The plain style shows the label nowhere, and the Mac does not pass it on to
            // VoiceOver, which then reads only the prompt.
            .accessibilityLabel(Text("Page or Search"))
            // The query and, during a search, what it found, as a search field reads them.
            .accessibilityValue(status.map { Text("\(Text(verbatim: text)), \($0)") } ?? Text(verbatim: text))
            .accessibilityHint(Text("Goes to a page number or searches the text of the slides."))
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .submitLabel(.go)
            #endif
            .focused(isFocused)
            .onSubmit(onSubmit)
            // Esc clears a search and closes the navigator also while typing; SwiftUI offers it
            // here before `navigatorEscapeKey`.
            .onKeyPress(.escape) {
                onEscape()
                return .handled
            }
            .onKeyPress(.downArrow) { onStep(true) ? .handled : .ignored }
            .onKeyPress(.upArrow) { onStep(false) ? .handled : .ignored }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Label("Clear Text", systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                        // The capsule's height and its trailing end take the tap, not only the
                        // small symbol.
                        .padding(.vertical, 8)
                        .padding(.horizontal, 12)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.vertical, -8)
                .padding(.trailing, -12)
                .foregroundStyle(.secondary)
                .help(Text("Clear Text"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// One thumbnail with its number, in the list on the leading side,
/// in the grid below (LAY-11).
private struct ThumbnailRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let cache: RenderCache
    let drawings: DocumentDrawings
    /// The audience's half with split notes (NOTES-02).
    let region: PageRegion
    let style: NavigatorStyle
    let page: Int
    let pageCount: Int
    /// The slide numbers the audience sees, shown instead of the page number (NAV-10).
    let numbers: SlideNumbers?
    /// The slide on screen: a frame in the accent color around the thumbnail.
    let isCurrent: Bool
    /// The page typed in the page field or the highlighted match, which Return shows: a
    /// lighter, dashed frame, so it differs from the current slide in more than color.
    let isHighlighted: Bool

    var body: some View {
        Group {
            if isNumberBelow {
                VStack(spacing: 2) {
                    thumbnail
                    number
                }
            } else {
                // The frame's inset is the only gap needed between number and slide.
                HStack(alignment: .bottom, spacing: Self.frameInset) {
                    number
                    thumbnail
                }
            }
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        // With the total: the lazy stack only holds the rows near the visible ones, so
        // VoiceOver cannot count them.
        .accessibilityLabel(SlideCounter(page: page, pageCount: pageCount, numbers: numbers).slideText)
        .accessibilityValue(accessibilityValue)
        // Only the slide on screen; the highlighted one says so in its value.
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    /// Whether Return shows this slide, and its page label.
    private var accessibilityValue: Text {
        let label = pageLabel.map { Text("Page label \($0)") }
        switch (isHighlighted, label) {
        case (true, let label?): return Text("\(Text("Highlighted")), \(label)")
        case (true, nil): return Text("Highlighted")
        case (false, let label?): return label
        case (false, nil): return Text(verbatim: "")
        }
    }

    /// The label on this page when the spoken slide number does not say it, as it is not a number.
    private var pageLabel: String? {
        numbers.flatMap { $0.counter(ofPage: page) == nil ? $0.text(ofPage: page) : nil }
    }

    /// In the list at the accessibility text sizes as well: next to a thumbnail in a narrow
    /// sidebar the build step would be cut off.
    private var isNumberBelow: Bool { style == .grid || dynamicTypeSize.isAccessibilitySize }

    private var number: some View {
        ZStack(alignment: .trailing) {
            // As wide as the largest number, so all thumbnails line up.
            if !isNumberBelow {
                ForEach(numbers?.widest ?? [pageCount.formatted()], id: \.self, content: Text.init)
                    .hidden()
            }
            Text(numbers?.text(ofPage: page) ?? (page + 1).formatted())
        }
            .lineLimit(1)
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }

    private var thumbnail: some View {
        SlideThumbnail(cache: cache, page: page, region: region)
            .drawingOverlay(drawings, page: page, region: region)
            // The frame sits just outside the thumbnail, so it grows with it.
            .padding(Self.frameInset)
            .overlay {
                if isCurrent {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(.tint, lineWidth: Self.frameInset)
                } else if isHighlighted {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(
                        .tint.secondary,
                        style: StrokeStyle(lineWidth: Self.frameInset, dash: [Self.frameInset * 2, Self.frameInset])
                    )
                }
            }
            // The number next to it sits a little above the slide's bottom edge (not the
            // frame's): flush with it, it looks as if it hangs below.
            .alignmentGuide(.bottom) { $0[.bottom] - Self.frameInset - Self.numberLift }
    }

    /// The width of the frame around the current slide, kept free around every thumbnail.
    private nonisolated static let frameInset: CGFloat = 3

    /// How far the number in the list sits above the slide's bottom edge.
    private nonisolated static let numberLift: CGFloat = 1
}

/// A slide image from the render cache's thumbnail store (PRE-02). Links are not active.
private struct SlideThumbnail: View {
    let cache: RenderCache
    let page: Int
    let region: PageRegion

    @Environment(\.displayScale) private var displayScale
    @State private var slide: RenderedSlide?
    @State private var box: PixelSize?

    private struct Request: Equatable {
        let cache: ObjectIdentifier
        let page: Int
        let region: PageRegion
        let box: PixelSize?
    }

    var body: some View {
        let scale = displayScale
        // White until the first render arrives: PDF pages are drawn on white paper.
        Color.white
            .aspectRatio(pageSize, contentMode: .fit)
            .overlay {
                if let slide, slide.pageIndex == page, slide.region == region {
                    Image(decorative: slide.image, scale: scale)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                }
            }
            .onGeometryChange(for: PixelSize.self) { proxy in
                PixelSize(
                    width: Int((proxy.size.width * scale).rounded(.up)),
                    height: Int((proxy.size.height * scale).rounded(.up))
                )
            } action: { newBox in
                box = newBox
            }
            .task(id: Request(cache: ObjectIdentifier(cache), page: page, region: region, box: box)) {
                await load()
            }
            .slideOutline()
    }

    private var pageSize: CGSize {
        let sizes = cache.info.pageSizes
        let size = sizes.indices.contains(page) ? sizes[page] : .zero
        let fitted = region.size(onPageOfSize: size)
        return fitted.width > 0 && fitted.height > 0 ? fitted : CGSize(width: 4, height: 3)
    }

    private func load() async {
        guard let box, box.width > 0, box.height > 0 else { return }
        // Resizing the sidebar changes the size many times a second; wait until it settles.
        if slide?.pageIndex == page, slide?.region == region {
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { return }
        }
        guard let rendered = try? await cache.thumbnail(page: page, region: region, fitting: box),
              !Task.isCancelled
        else { return }
        slide = rendered
    }
}
