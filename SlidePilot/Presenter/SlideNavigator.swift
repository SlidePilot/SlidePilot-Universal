import SlidePilotCore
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
            SlideNavigator(session: session, presentation: .sheet)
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

    /// Draw mode needs no rule here: it closes the navigator (DRAW-05).
    private var sheetBinding: Binding<Bool> {
        Binding {
            session.isNavigatorDisplayed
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
            SlideNavigator(session: session, presentation: .sidebar)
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
    /// field offers Esc to the same rule before this.
    func navigatorEscapeKey(_ session: PresentationSession) -> some View {
        onKeyPress(.escape) { session.navigatorEscape() ? .handled : .ignored }
    }
}

extension PresentationSession {
    /// The one Esc rule of the navigator: while it is open and the notes are not edited, a
    /// break ends first (CUR-04), then a search is cleared, as a search field does, then the
    /// navigator closes. `false` if Esc is left to others.
    func navigatorEscape() -> Bool {
        guard isNavigatorDisplayed, !notes.isEditing else { return false }
        guard !endBreak() else { return true }
        if !navigatorSearch.field.escape(in: NavigatorDeck(self)) {
            isNavigatorDisplayed = false
        }
        return true
    }

    /// ↓ and ↑ while the navigator's field has the keyboard step through its matches, as the
    /// field's own handler does (LAY-06). The slide keys of the presenter and of the compact
    /// sheet see them first on the Mac, so they ask here before changing the slide (#354).
    /// `false` if the field holds no search: the arrows then change the slide.
    func navigatorFieldStep(_ key: SlideKey, shift: Bool) -> Bool {
        guard isNavigatorDisplayed, !shift, key == .down || key == .up else { return false }
        return navigatorSearch.step(forward: key == .down, in: self) != .ignored
    }
}
