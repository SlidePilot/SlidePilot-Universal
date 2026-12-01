import SlidePilotCore
import SlidePilotRendering
import SwiftUI

extension FocusedValues {
    /// The session of the focused presenter window, for Slide Overview (LAY-11).
    @Entry var slideOverview: PresentationSession?
}

extension PresentationSession {
    /// Whether the overview is on screen. Draw mode blocks slide changes, so it has none (DRAW-05).
    fileprivate var showsOverview: Bool {
        isOverviewDisplayed && !drawing.isActive
    }
}

extension View {
    /// Covers the presenter's slots with the slide overview (LAY-11) on the Mac and in
    /// regular sizes. The slots stay behind it, so the current slide keeps the render cache
    /// on the neighboring slides and its videos playing.
    func slideOverviewCover(_ session: PresentationSession) -> some View {
        modifier(SlideOverviewCover(session: session))
    }

    /// The overview's menu command and, in compact sizes, its sheet. Apply it outside the
    /// navigator's split view, whose columns report their own, narrower size classes.
    func slideOverviewPresentation(_ session: PresentationSession) -> some View {
        modifier(SlideOverviewPresentation(session: session))
    }

    /// The overview's keys: Esc closes it wherever the focus is; on iPad and iPhone also the
    /// arrows and Return. Key presses reach the outermost view first there, so apply it
    /// outside the slide-change keys and `navigatorEscapeKey(_:)`.
    func slideOverviewKeys(_ session: PresentationSession) -> some View {
        modifier(SlideOverviewKeyPresses(session: session))
    }
}

/// Slide Overview in the Moderator menu, with the plain **G** (LAY-11).
struct SlideOverviewMenuItem: View {
    @FocusedValue(\.slideOverview) private var session

    var body: some View {
        // Read here, not only in the binding, so the view observes it.
        let isShown = session?.isOverviewDisplayed ?? false
        Toggle("Slide Overview", isOn: Binding { isShown } set: { session?.isOverviewDisplayed = $0 })
            .plainKeyShortcut("g")
            .disabled(session == nil || session?.drawing.isActive == true)
    }
}

/// The overview button in `PresenterToolbar`.
struct SlideOverviewToggle: View {
    let session: PresentationSession

    var body: some View {
        let isShown = session.isOverviewDisplayed
        Toggle(isOn: Binding { isShown } set: { session.isOverviewDisplayed = $0 }) {
            Label("Slide Overview", systemImage: "square.grid.2x2")
        }
        .help(Text("Show all slides as a grid"))
    }
}

private struct SlideOverviewCover: ViewModifier {
    let session: PresentationSession
    @Environment(\.presenterToolbarFocus) private var toolbarFocus

    func body(content: Content) -> some View {
        // Only compact sizes have another focus; they use the sheet.
        let isShown = session.showsOverview && toolbarFocus == .none
        content
            .opacity(isShown ? 0 : 1)
            .allowsHitTesting(!isShown)
            .accessibilityHidden(isShown)
            .overlay {
                if isShown {
                    SlideOverview(session: session)
                        #if os(iOS)
                        // Takes horizontal drags, so they don't change the slide (NAV-01).
                        .gesture(DragGesture(minimumDistance: 30))
                        #endif
                }
            }
    }
}

private struct SlideOverviewPresentation: ViewModifier {
    let session: PresentationSession

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var usesSheet: Bool {
        horizontalSizeClass == .compact || verticalSizeClass == .compact
    }
    #endif

    func body(content: Content) -> some View {
        content
            .onChange(of: session.drawing.isActive) { _, isDrawing in
                if isDrawing { session.isOverviewDisplayed = false }
            }
            // The mouse now points at the grid, not at the slide (PTR-01).
            .onChange(of: session.isOverviewDisplayed) { _, isDisplayed in
                if isDisplayed { session.pointer.presenterEnded() }
            }
            #if os(iOS)
            // The overview hides the notes, so their keyboard goes away (NOTES-04). On the Mac
            // `SlideOverviewKeyView` takes the keyboard from them, which ends editing too.
            .onChange(of: session.isOverviewDisplayed) { _, isDisplayed in
                if isDisplayed { session.notes.finishEditing() }
            }
            .onChange(of: session.notes.isEditing) { _, isEditing in
                if isEditing { session.isOverviewDisplayed = false }
            }
            .sheet(isPresented: sheetBinding) {
                SlideOverview(session: session)
                    .padding(.top)
                    .modifier(KeyboardFocus())
                    // While the sheet has the keyboard, the presenter's keys may not arrive, so
                    // a clicker's Page Up and Page Down are handled here too (NAV-01).
                    .onKeyPress(.pageUp) {
                        session.showPreviousPage()
                        return .handled
                    }
                    .onKeyPress(.pageDown) {
                        session.nextSlideCommand()
                        return .handled
                    }
                    .modifier(SlideOverviewKeyPresses(session: session))
                    // A clicker's black screen key (CUR-01).
                    .blackCurtainKey(session)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            // The navigator's sheet is in the way of this one, and the other way round.
            .focusedSceneValue(\.slideOverview, usesSheet && session.isNavigatorDisplayed ? nil : session)
            .focusedSceneValue(\.isEditingText, usesSheet && session.showsOverview ? true : nil)
            // Like the navigator, an open overview must not turn into a sheet unasked when an
            // iPad window gets narrow.
            .onChange(of: usesSheet) { session.isOverviewDisplayed = false }
            #else
            .focusedSceneValue(\.slideOverview, session)
            #endif
    }

    #if os(iOS)
    private var sheetBinding: Binding<Bool> {
        Binding {
            usesSheet && session.showsOverview
        } set: {
            session.isOverviewDisplayed = $0
        }
    }
    #endif
}

/// What a key press does in the overview. Arrows move the selection; a clicker's Page Up and
/// Page Down still change slides.
enum SlideOverviewKey {
    case move(SlideOverviewGrid.Move)
    case choose, close, previousSlide, nextSlide, blackScreen
}

#if os(iOS)
/// Hands key presses to the overview on screen.
private final class SlideOverviewKeys {
    private(set) var handle: ((SlideOverviewKey) -> Bool)?
    private var owner: UUID?

    func register(_ owner: UUID, handle: @escaping (SlideOverviewKey) -> Bool) {
        self.owner = owner
        self.handle = handle
    }

    /// A closing sheet can disappear after the next overview has registered; that one stays.
    func unregister(_ owner: UUID) {
        guard self.owner == owner else { return }
        self.owner = nil
        handle = nil
    }
}

private extension EnvironmentValues {
    @Entry var slideOverviewKeys: SlideOverviewKeys?
}

/// Takes the hardware keyboard when the view appears, for the sheet.
private struct KeyboardFocus: ViewModifier {
    @FocusState private var hasKeyboardFocus: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .focused($hasKeyboardFocus)
            .task {
                // Focus can only move once the view is in the window.
                await Task.yield()
                hasKeyboardFocus = true
            }
    }
}
#endif

private struct SlideOverviewKeyPresses: ViewModifier {
    let session: PresentationSession
    #if os(iOS)
    @State private var ownKeys = SlideOverviewKeys()
    /// The sheet shares the presenter's, so either of them can handle a press: which one gets
    /// it depends on where the keyboard focus is.
    @Environment(\.slideOverviewKeys) private var sharedKeys
    @FocusedValue(\.isEditingText) private var isEditingText
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var keys: SlideOverviewKeys { sharedKeys ?? ownKeys }
    #endif

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .environment(\.slideOverviewKeys, keys)
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                let move: SlideOverviewGrid.Move = switch press.key {
                case .leftArrow: .left
                case .rightArrow: .right
                case .upArrow: .up
                default: .down
                }
                return handle(.move(move))
            }
            .onKeyPress(.return) { handle(.choose) }
            #endif
            .onKeyPress(.escape) {
                guard session.showsOverview, !session.notes.isEditing else { return .ignored }
                session.isOverviewDisplayed = false
                return .handled
            }
    }

    #if os(iOS)
    private func handle(_ key: SlideOverviewKey) -> KeyPress.Result {
        // The navigator's page field keeps its keys. The sheet, which sets this value too, has
        // no text field.
        let isSheet = horizontalSizeClass == .compact || verticalSizeClass == .compact
        guard session.showsOverview, isSheet || isEditingText != true else { return .ignored }
        return keys.handle?(key) == true ? .handled : .ignored
    }
    #endif
}

/// All slides as a grid of large thumbnails (LAY-11). Arrow keys move the selection, Return
/// shows the selected slide, Esc closes; a click or tap shows a slide. The selection follows
/// slide changes from elsewhere, e.g. a clicker's Page Down or the remote.
private struct SlideOverview: View {
    let session: PresentationSession

    @State private var selection: Int
    @AccessibilityFocusState private var voiceOverPage: Int?
    @ScaledMetric(relativeTo: .caption) private var minimumItemWidth = Self.baseItemWidth
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.slideOverviewKeys) private var keys
    @State private var keysID = UUID()
    #endif

    private static let baseItemWidth: CGFloat = 220
    private static let spacing: CGFloat = 16

    init(session: PresentationSession) {
        self.session = session
        _selection = State(initialValue: session.currentPage)
    }

    private var itemWidth: CGFloat {
        #if os(iOS)
        // Two columns on a portrait phone.
        horizontalSizeClass == .compact ? minimumItemWidth * 0.7 : minimumItemWidth
        #else
        minimumItemWidth
        #endif
    }

    var body: some View {
        let pageCount = session.cache.info.pageCount
        // The width is needed before the first layout, so the first scroll lands on the slide.
        GeometryReader { geometry in
            let grid = SlideOverviewGrid(
                pageCount: pageCount, width: geometry.size.width - 2 * Self.spacing,
                minimumItemWidth: itemWidth, spacing: Self.spacing
            )
            VStack(spacing: 0) {
                // Keeps the thumbnails from scrolling under the clock and the toolbar, where
                // white slides would make the time hard to read.
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(
                            columns: Array(
                                repeating: GridItem(.flexible(), spacing: Self.spacing, alignment: .top),
                                count: grid.columns
                            ),
                            spacing: Self.spacing
                        ) {
                            ForEach(0..<pageCount, id: \.self) { page in
                                Button {
                                    choose(page)
                                } label: {
                                    SlideOverviewItem(
                                        session: session, page: page, pageCount: pageCount,
                                        isSelected: page == selection
                                    )
                                }
                                .buttonStyle(.plain)
                                #if os(macOS)
                                // The arrows and Return choose; Tab would add a second highlight.
                                .focusable(false)
                                #endif
                                .accessibilityFocused($voiceOverPage, equals: page)
                            }
                        }
                        .padding(Self.spacing)
                    }
                    .onChange(of: session.currentPage, initial: true) { _, page in
                        selection = page
                        proxy.scrollTo(page, anchor: .center)
                    }
                    .onChange(of: selection) { _, page in
                        proxy.scrollTo(page)
                    }
                    .onChange(of: grid) { _, grid in
                        // Also after a reload that made the deck shorter (DOC-08).
                        selection = grid.clamped(selection)
                        proxy.scrollTo(selection, anchor: .center)
                    }
                }
            }
            #if os(macOS)
            .background {
                SlideOverviewKeyView { handle($0, in: grid) }
                    .accessibilityHidden(true)
            }
            #else
            .onChange(of: grid, initial: true) { _, grid in
                keys?.register(keysID) { handle($0, in: grid) }
            }
            .onDisappear { keys?.unregister(keysID) }
            #endif
        }
        .task {
            // Focus can only move once the grid is in the window.
            await Task.yield()
            voiceOverPage = selection
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Slide Overview"))
        // VoiceOver's two-finger scrub.
        .accessibilityAction(.escape) { session.isOverviewDisplayed = false }
    }

    private func handle(_ key: SlideOverviewKey, in grid: SlideOverviewGrid) -> Bool {
        switch key {
        case .move(let move):
            let page = grid.page(after: move, from: selection)
            selection = page
            // VoiceOver's cursor doesn't follow the arrows: the slide's lazy cell may not exist yet.
            AccessibilityNotification.Announcement(
                String(localized: "Slide \(page + 1) of \(grid.pageCount)")
            ).post()
        case .choose: choose(selection)
        case .close: session.isOverviewDisplayed = false
        case .previousSlide: session.showPreviousPage()
        case .nextSlide: session.nextSlideCommand()
        case .blackScreen: session.curtain.toggle(.black)
        }
        return true
    }

    private func choose(_ page: Int) {
        session.showPage(page)
        session.isOverviewDisplayed = false
    }
}

/// One slide of the overview with its number: a frame around the selected slide, a lighter
/// frame and a symbol at the slide on screen.
private struct SlideOverviewItem: View {
    let session: PresentationSession
    let page: Int
    let pageCount: Int
    let isSelected: Bool

    var body: some View {
        let isCurrent = page == session.currentPage
        let region = session.audienceRegion
        VStack(spacing: 4) {
            SlideThumbnail(cache: session.cache, page: page, region: region)
                .drawingOverlay(session.drawing.drawings, page: page, region: region)
                // The frame sits just outside the thumbnail, like the navigator's.
                .padding(4)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 4).strokeBorder(.tint, lineWidth: 4)
                    } else if isCurrent {
                        RoundedRectangle(cornerRadius: 4).strokeBorder(.tint.secondary, lineWidth: 4)
                    }
                }
            HStack(spacing: 4) {
                if isCurrent {
                    Image(systemName: PresenterSlot.current.systemImage)
                }
                Text(page + 1, format: .number)
                    .monospacedDigit()
            }
            .font(.callout)
            .foregroundStyle(isCurrent ? .primary : .secondary)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        // With the total: the lazy grid only holds the rows near the visible ones.
        .accessibilityLabel(Text("Slide \(page + 1) of \(pageCount)"))
        .accessibilityValue(isCurrent ? Text("Current Slide") : Text(verbatim: ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
