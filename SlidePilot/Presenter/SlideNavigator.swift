import SlidePilotCore
import SlidePilotRendering
import SwiftUI

extension FocusedValues {
    /// The session of the focused presenter window, for Show Navigator (LAY-06).
    @Entry var slideNavigator: PresentationSession?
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

    #if os(iOS)
    // Read outside the split view: its columns report their own, narrower size class.
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// Compact height counts too: a large iPhone in landscape has regular width, but a
    /// sidebar there leaves the slides column compact and too small to read the slides.
    /// It also keeps a phone on the sheet in both orientations, so rotating it neither
    /// swaps the presentation nor changes the stored navigator setting. (The iPhone Duo's
    /// inner display is regular both ways and keeps the sidebar.)
    private var usesSheet: Bool {
        sizeClass == .compact || verticalSizeClass == .compact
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
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Show Navigator", systemImage: "rectangle.grid.1x2") {
                            session.isNavigatorDisplayed = true
                        }
                        .help(Text("Show the slide navigator"))
                        // Layout changes are locked in draw mode (DRAW-05).
                        .disabled(session.drawing.isActive)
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
                .toolbar(removing: session.drawing.isActive ? .sidebarToggle : nil)
                #endif
                // The old navigator was 180 pt wide; now it can be resized (approved deviation),
                // up to several grid columns (LAY-11). Last in the chain: a toolbar modifier
                // outside it makes both platforms ignore these widths.
                .navigationSplitViewColumnWidth(min: 120, ideal: 180, max: 800)
        } detail: {
            detail
                // A wide navigator leaves the slides readable, e.g. on an upright iPad.
                .navigationSplitViewColumnWidth(min: 400, ideal: 700)
        }
        // The slides make room for the navigator instead of being covered, like in the old app.
        .navigationSplitViewStyle(.balanced)
        .focusedSceneValue(\.slideNavigator, session)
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

extension View {
    /// Esc closes the navigator (LAY-06). Apply it outside the view that takes the keyboard
    /// in the presenter, so Esc arrives wherever the focus is.
    func navigatorEscapeKey(_ session: PresentationSession) -> some View {
        onKeyPress(.escape) {
            guard session.isNavigatorDisplayed, !session.notes.isEditing else { return .ignored }
            // Escape ends a break first (CUR-04); from the page field it arrives here first.
            guard !session.endBreak() else { return .handled }
            session.isNavigatorDisplayed = false
            return .handled
        }
    }
}

/// Show Navigator in the Moderator menu with the old app's plain **O** (LAY-06).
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
/// (LAY-12). The current slide has a frame; choosing a thumbnail shows that slide. A number typed in the field
/// highlights a thumbnail and Return jumps to it.
struct SlideNavigator: View {
    let session: PresentationSession
    /// In the compact sheet the navigator covers the slides, so choosing one closes it.
    /// Also tells the sheet from the sidebar for the row insets.
    let closesOnSelection: Bool

    @AppStorage(NavigatorStyle.storageKey) private var style = NavigatorStyle.list
    @State private var columns = 1
    @State private var width: CGFloat = 0
    @State private var pageNumber = ""
    @FocusState private var isPageFieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pageCount: Int { session.cache.info.pageCount }

    /// The PDF's bookmarks for the contents (LAY-12); empty if it has none.
    private var outline: DocumentOutline { session.cache.info.outline }

    /// The stored style, or the list for the contents of a PDF without an outline.
    private var shownStyle: NavigatorStyle { style.shown(hasOutline: !outline.isEmpty) }

    /// The space around a row: vertically what the system's sidebar list (Mac, iPad) and
    /// plain list (sheet) give their rows. Horizontally the page field's and the grid's
    /// margin everywhere; the iPad sidebar list's deeper inset only made the thumbnails smaller.
    private var rowInsets: EdgeInsets {
        // The grid has its own spacing.
        guard shownStyle == .list else { return EdgeInsets() }
        #if os(macOS)
        let vertical: CGFloat = 4
        #else
        let vertical: CGFloat = closesOnSelection ? 15 : 11
        #endif
        return EdgeInsets(top: vertical, leading: 16, bottom: vertical, trailing: 16)
    }

    var body: some View {
        let highlighted = NavigatorPageField.page(for: pageNumber, pageCount: pageCount, labels: session.pageLabels)
        Group {
            if shownStyle == .contents {
                NavigatorOutline(session: session, outline: outline, choose: choose)
            } else {
                thumbnails(style: shownStyle, highlighted: highlighted)
            }
        }
        // Typing a letter or digit in the thumbnails moves it to the page field, like the old
        // app. The contents never take the keyboard (see `NavigatorOutline`).
        .onKeyPress(phases: .down) { press in
            guard press.modifiers.subtracting(.shift).isEmpty,
                  let character = press.characters.first,
                  press.characters.count == 1,
                  NavigatorPageField.startsInput(character)
            else { return .ignored }
            pageNumber = press.characters
            isPageFieldFocused = true
            return .handled
        }
        // The old app replaced a half-typed number on every page change.
        .onChange(of: session.currentPage) { pageNumber = "" }
        .modifier(PageNumberField(text: $pageNumber, isFocused: $isPageFieldFocused, hasOutline: !outline.isEmpty) {
            guard let highlighted else { return }
            choose(highlighted)
            // The old app selected the number so the next one replaces it.
            pageNumber = ""
        } onEscape: {
            guard !session.endBreak() else { return }
            session.isNavigatorDisplayed = false
        })
        #if os(macOS)
        // The page field takes the keyboard whenever the navigator opens, like in the old
        // app, so a page number can be typed right after O. Not on iPad, where it would
        // bring up the on-screen keyboard.
        .task(id: session.isNavigatorDisplayed) {
            guard session.isNavigatorDisplayed else { return }
            // Focus can only move once the field is in the window.
            await Task.yield()
            isPageFieldFocused = true
        }
        #endif
        // Set only while focused, so it does not hide the notes editor's value.
        .focusedSceneValue(\.isEditingText, isPageFieldFocused ? true : nil)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Slide Navigator"))
    }

    private func thumbnails(style: NavigatorStyle, highlighted: Int?) -> some View {
        ScrollViewReader { proxy in
            // A lazy stack, not a `List`: a list guesses the height of rows it has not laid
            // out yet (on the Mac far too low for thumbnails), so a scroll to a distant slide
            // stops short of it. The stack takes the height from the rows it has laid out, and
            // one scroll lands on the slide. No selection either: the current slide has a
            // frame around its thumbnail, and the arrow keys reach the presenter, which
            // changes the slide.
            ScrollView {
                NavigatorThumbnails(style: style, pageCount: pageCount, columns: $columns) { page in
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
                    .padding(rowInsets)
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
            .onChange(of: highlighted) { _, page in
                guard let page else { return }
                withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(page) }
            }
            // A closed sidebar does not scroll; show the current slide when it opens again.
            .onChange(of: session.isNavigatorDisplayed) { _, isDisplayed in
                guard isDisplayed else { return }
                proxy.scrollTo(session.currentPage)
            }
        }
    }

    private func choose(_ page: Int) {
        session.showPage(page)
        if closesOnSelection {
            session.isNavigatorDisplayed = false
        }
    }
}

/// What decides where the thumbnails are.
private struct NavigatorArrangement: Equatable {
    let style: NavigatorStyle
    let columns: Int
    let width: CGFloat
}

/// The page-number field above the thumbnails, with the list and grid switch (LAY-11). A
/// plain text field on both platforms: the Mac sidebar's search field selects its text on
/// Return instead of submitting it, and the iPad column bar that would hold a search field
/// is hidden.
private struct PageNumberField: ViewModifier {
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    /// Whether the switch offers the contents (LAY-12).
    let hasOutline: Bool
    let onSubmit: () -> Void
    let onEscape: () -> Void

    func body(content: Content) -> some View {
        // Above the thumbnails, not over them: the thumbnails never scroll under the field.
        VStack(spacing: 0) {
            // A capsule of Liquid Glass like the system's search fields in bars; a search
            // field itself is not used (see above).
            TextField(text: $text, prompt: Text("Page Number")) {
                Text("Page Number")
            }
            .textFieldStyle(.plain)
            // The plain style shows the label nowhere, and the Mac does not pass it on to
            // VoiceOver, which then reads only the prompt.
            .accessibilityLabel(Text("Page Number"))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassEffect(.regular.interactive(), in: .capsule)
            #if os(iOS)
            // Digits with a Return key.
            .keyboardType(.numbersAndPunctuation)
            .submitLabel(.go)
            #endif
            .focused(isFocused)
            .onSubmit(onSubmit)
            // Esc closes the navigator also while typing, like in the old app.
            .onKeyPress(.escape) {
                onEscape()
                return .handled
            }
            .modifier(NavigatorStyleSwitch(hasOutline: hasOutline))
            .padding()
            content
        }
    }
}

/// One thumbnail with its number, in the list on the leading side like in the old app,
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
    /// The page typed in the page field, before Return jumps to it: a lighter frame.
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
        .accessibilityValue(pageLabel.map { Text("Page label \($0)") } ?? Text(verbatim: ""))
        // The slide on screen, or the page typed in the page field that Return shows.
        .accessibilityAddTraits(isCurrent || isHighlighted ? .isSelected : [])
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
                    RoundedRectangle(cornerRadius: 4).strokeBorder(.tint.secondary, lineWidth: Self.frameInset)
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
