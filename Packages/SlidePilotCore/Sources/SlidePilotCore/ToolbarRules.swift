/// How much room a presenter or remote window has, from its size classes (iPhone, iPad).
/// The Mac is always `regular`. Both rules that depend on the size live here, so every view
/// reads the size classes the same way.
public struct PresenterSize: Sendable, Hashable {
    public var isWidthCompact: Bool
    public var isHeightCompact: Bool

    public init(isWidthCompact: Bool, isHeightCompact: Bool) {
        self.isWidthCompact = isWidthCompact
        self.isHeightCompact = isHeightCompact
    }

    public static let regular = PresenterSize(isWidthCompact: false, isHeightCompact: false)

    /// The toolbar is compact in a tall, narrow window: an iPhone in portrait, a narrow iPad
    /// window. Every iPhone in landscape (compact height) gets the regular bar of the iPad,
    /// so the room the wide window has shows the live tools.
    public var hasCompactBar: Bool {
        isWidthCompact && !isHeightCompact
    }

    /// Whether the system gives the bar an overflow menu: only in compact width. A regular
    /// width puts overflow items in the middle of the bar.
    public var hasOverflowMenu: Bool {
        isWidthCompact
    }

    /// The slide navigator is a sheet instead of a sidebar on compact width or height: a
    /// sidebar in a large iPhone in landscape leaves the slides column too small, and a phone
    /// keeps the sheet in both orientations (LAY-06).
    public var showsNavigatorAsSheet: Bool {
        isWidthCompact || isHeightCompact
    }
}

/// Which toolbar items the presenter and the remote show, where each one goes and where the
/// group separators are (#324). The app maps the answers to toolbar placements and renders
/// them; it decides nothing about placement itself.
///
/// The rules in short:
/// - A regular bar (Mac, iPad, iPhone in landscape) keeps every shown item in the bar. In
///   compact height (iPhone in landscape) Layout, Notes, Import and Export and Settings go
///   into the system's overflow menu where there is one (compact width), or share one menu
///   in the bar (large iPhone), so the bar keeps room for the status and Done.
/// - A compact bar keeps navigation, Time and Draw; the other items live in its overflow
///   menu. While drawing Time moves there too, while the notes are edited also Draw, so the
///   drawing tools or Done stay in the bar (#152, #189).
/// - An iPhone in portrait has its drawing tools in the bottom bar (DRAW-12). A narrow iPad
///   window, which has the same size classes, keeps them in the bar.
/// - Draw mode hides the navigator, Layout and Notes (DRAW-05). On iPhone and iPad Draw and
///   its tools lead the trailing groups, so a full bar drops Time and the live tools first
///   (DRAW-03).
/// - The remote shows Time (while the host sends it), Curtain, Draw (while the host sends its
///   drawing) and Layout, all in the bar. While it draws, the presenter's rules apply to these
///   items too (REM-08).
public struct ToolbarRules: Sendable, Hashable {
    public enum Platform: Sendable, Hashable, CaseIterable {
        case mac
        /// iPad and iPhone: the same rules, the size decides; `isPhone` only moves the drawing
        /// tools.
        case touch
    }

    public enum Surface: Sendable, Hashable, CaseIterable {
        case presenter
        case remote
    }

    public enum Item: Sendable, Hashable, CaseIterable {
        /// Show Navigator (the Mac's sidebar button, the iPad's sidebar button, or the
        /// button that opens the navigator sheet).
        case navigator
        /// Go Back, the Navigation menu on iPhone and iPad.
        case goBack
        case time
        case pointer
        case curtain
        case draw
        /// Color, Clear and White Canvas while drawing.
        case drawingTools
        /// How to present on a second screen (iPhone, iPad without one).
        case externalDisplay
        case layout
        /// The Notes menu (iPhone, iPad; the Mac has the View and Format menus).
        case notes
        /// Import and Export (iPhone, iPad; the Mac has the File menu).
        case fileTransfer
        /// iPhone, iPad; the Mac has the Settings window.
        case settings
        /// Start Presentation (Mac).
        case startPresentation
        /// Done while the notes are edited (iPhone, iPad).
        case done
    }

    public enum Place: Sendable, Hashable {
        case hidden
        case bar
        /// The system's toolbar at the bottom of the screen (iPhone).
        case bottomBar
        case overflow
        /// In the bar's document menu, with the other document items (compact height).
        case documentMenu
    }

    /// The groups of the trailing items, in their usual order (`groups` gives the order of a
    /// bar). A separator stands between two groups that both have items in the bar.
    public enum Group: Sendable, Hashable, CaseIterable {
        case time
        /// Pointer, Curtain and Draw.
        case liveTools
        /// Draw and its tools while drawing (iPhone, iPad).
        case drawing
        case externalDisplay
        /// Layout and the other document items; the remote's Layout.
        case document
        /// Start Presentation (Mac).
        case presentation
    }

    public enum TimeStyle: Sendable, Hashable {
        /// One split button (Mac).
        case split
        /// Start/Stop and a menu in one capsule (regular bar).
        case pair
        /// A Time menu with Start/Stop as its first item (compact bar).
        case menu
    }

    public let platform: Platform
    public let surface: Surface
    public let size: PresenterSize
    /// Whether the device is an iPhone: the size classes cannot tell one in portrait from a
    /// narrow iPad window.
    public let isPhone: Bool
    public let isDrawing: Bool
    public let isEditingNotes: Bool
    public let hasExternalDisplay: Bool
    /// The remote shows Time only while the host sends its time.
    public let hasTime: Bool
    /// The remote shows Draw only once the host sent its drawing (REM-08).
    public let hasDrawing: Bool

    public init(
        platform: Platform,
        surface: Surface = .presenter,
        size: PresenterSize,
        isPhone: Bool = false,
        isDrawing: Bool = false,
        isEditingNotes: Bool = false,
        hasExternalDisplay: Bool = false,
        hasTime: Bool = true,
        hasDrawing: Bool = true
    ) {
        self.platform = platform
        self.surface = surface
        // The Mac has no size classes.
        self.size = platform == .mac ? .regular : size
        self.isPhone = platform == .touch && isPhone
        self.isDrawing = isDrawing && (surface == .presenter || hasDrawing)
        // The remote shows the notes only.
        self.isEditingNotes = surface == .presenter && isEditingNotes
        self.hasExternalDisplay = hasExternalDisplay
        self.hasTime = hasTime
        self.hasDrawing = hasDrawing
    }

    /// Whether the bar is compact: it then has an overflow menu, and the status next to the
    /// title (curtain warning, break) shows its symbol only.
    public var isCompact: Bool {
        size.hasCompactBar
    }

    public var showsNavigatorAsSheet: Bool {
        size.showsNavigatorAsSheet
    }

    public var timeStyle: TimeStyle {
        if platform == .mac { return .split }
        return isCompact ? .menu : .pair
    }

    public func isShown(_ item: Item) -> Bool {
        place(item) != .hidden
    }

    public func isInBar(_ item: Item) -> Bool {
        place(item) == .bar
    }

    /// Whether Layout, Notes, Import and Export and Settings share one menu in the bar.
    public var hasDocumentMenu: Bool {
        place(.settings) == .documentMenu
    }

    public func place(_ item: Item) -> Place {
        guard exists(item) else { return .hidden }
        // With so few items the remote's bar has room for all, until the drawing tools come.
        guard surface == .presenter || isDrawing else { return .bar }
        // A regular bar has no overflow menu; in compact height its document items share one
        // menu.
        guard isCompact else {
            guard group(of: item) == .document, platform == .touch, size.isHeightCompact else { return .bar }
            // One ellipsis only: the system's overflow menu where there is one.
            return size.hasOverflowMenu ? .overflow : .documentMenu
        }
        switch item {
        case .navigator, .done:
            return .bar
        case .drawingTools:
            return isPhone ? .bottomBar : .bar
        case .time:
            return isDrawing || isEditingNotes ? .overflow : .bar
        case .draw:
            // Draw ends draw mode, so it stays while drawing.
            return isEditingNotes && !isDrawing ? .overflow : .bar
        case .goBack, .pointer, .curtain, .externalDisplay, .layout, .notes, .fileTransfer, .settings,
             .startPresentation:
            return .overflow
        }
    }

    /// The group of a trailing item; `nil` for the leading items and Done.
    public func group(of item: Item) -> Group? {
        switch item {
        case .navigator, .goBack, .done: nil
        case .time: .time
        case .pointer, .curtain: .liveTools
        // The Mac keeps Draw and its tools in one item next to Curtain (DRAW-03).
        case .draw: platform == .touch && isDrawing ? .drawing : .liveTools
        case .drawingTools: platform == .touch ? .drawing : .liveTools
        case .externalDisplay: .externalDisplay
        case .layout, .notes, .fileTransfer, .settings: .document
        case .startPresentation: .presentation
        }
    }

    /// The trailing groups from leading to trailing. The system drops items from the
    /// trailing end of a full bar, so while drawing on iPhone and iPad Draw and its tools come
    /// first: they matter most then (DRAW-03). The Mac keeps them in one item next to Curtain.
    public var groups: [Group] {
        guard drawingLeads else { return Group.allCases }
        return [.drawing] + Group.allCases.filter { $0 != .drawing }
    }

    /// Whether Draw and its tools come before Time (iPhone and iPad, while drawing).
    public var drawingLeads: Bool {
        platform == .touch && isDrawing
    }

    /// Whether a separator goes before `group`: it and an earlier group have items in the
    /// bar.
    public func hasSeparator(before group: Group) -> Bool {
        guard hasItemsInBar(group), let index = groups.firstIndex(of: group) else { return false }
        return groups[..<index].contains { hasItemsInBar($0) }
    }

    /// Items in the bar, or in the document menu, whose button is in the bar.
    private func hasItemsInBar(_ group: Group) -> Bool {
        Item.allCases.contains { item in
            self.group(of: item) == group && [.bar, .documentMenu].contains(place(item))
        }
    }

    private func exists(_ item: Item) -> Bool {
        switch surface {
        case .remote:
            switch item {
            case .time: hasTime
            case .curtain: true
            case .draw: hasDrawing
            case .drawingTools: isDrawing
            // Locked in draw mode, like the presenter's (DRAW-05).
            case .layout: !isDrawing
            default: false
            }
        case .presenter:
            switch item {
            case .goBack, .time, .pointer, .curtain, .draw:
                true
            // Layout changes are locked in draw mode (DRAW-05).
            case .navigator, .layout:
                !isDrawing
            case .notes:
                platform == .touch && !isDrawing
            case .drawingTools:
                isDrawing
            case .externalDisplay:
                platform == .touch && !hasExternalDisplay
            case .fileTransfer, .settings:
                platform == .touch
            case .startPresentation:
                platform == .mac
            case .done:
                platform == .touch && isEditingNotes
            }
        }
    }
}
