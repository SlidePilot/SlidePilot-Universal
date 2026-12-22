/// Which menu command is on in which window and state (#336). The menu items ask this for
/// the window's part; what depends on their own data (a timer to turn off, a slide to go
/// back to, matches to step through) they still check themselves.
///
/// The rules in short:
/// - Plain-letter shortcuts (B W F C D S R T A P N O) and ⇧← ⇧→ are off whenever text can
///   be typed or a sheet is open (`TextInput.blocksPlainKeys`): a typed letter never changes
///   the presentation, and Shift with an arrow selects text (NAV-10, CUR-01, LAY-06).
/// - Under a sheet, an alert or a file panel only the slide commands (Previous, Next, First
///   and Last Slide, Go Back) and the zoom stay on: nothing opens another sheet or changes what lies under the open one.
/// - Draw mode locks the navigator, the layout, the Notes choice and the notes size
///   (DRAW-05). Clear Drawing and White Canvas need draw mode.
/// - The Format menu needs the notes in edit state; while they are, ⌘+ and ⌘- change their
///   size instead of the zoom (NOTES-04, NOTES-05).
/// - The Mac presentation window has no Set Timer, no custom break and no navigator: their
///   sheets and the sidebar belong to the presenter (TIME-03, CUR-04, LAY-06).
/// - The remote has the slide, zoom, time and layout commands, and the drawing commands once
///   the host sent its drawing; all but the layout commands are off while it reconnects
///   (REM-07, REM-08, TIME-09).
public struct CommandRules: Sendable, Hashable {
    public enum Window: Sendable, Hashable, CaseIterable {
        case presenter
        /// The Mac presentation window.
        case presentation
        case remote
    }

    public enum Command: Sendable, Hashable, CaseIterable {
        /// ⌃⌘← and ⌃⌘→ (NAV-02).
        case previousSlide, nextSlide
        /// First and Last Slide, ⌃⌘↑ and ⌃⌘↓; the remote has no message for them (NAV-02).
        case firstLastSlide
        /// Previous and Next Frame, ⇧← and ⇧→ (NAV-10).
        case frame
        /// ⌃G (NAV-03).
        case goBack
        /// Black Curtain, White Curtain and Freeze Screen: B, W, F (CUR-01, CUR-05).
        case curtain
        /// Zoom In and Out, Show Whole Slide, Zoomed Area (PRE-03).
        case zoom
        /// Show Pointer, C (PTR-01).
        case showPointer
        /// ⌘1 … ⌘7 (PTR-02).
        case pointerAppearance
        /// Draw, D (DRAW-01).
        case draw
        /// Clear Drawing (⌃C) and White Canvas (⌃⇧K) (DRAW-04).
        case drawingTools
        /// S and R (TIME-02).
        case startStopTime, resetTime
        /// Set Timer…, T (TIME-03).
        case setTimer
        /// Turn Off Timer (TIME-04).
        case turnOffTimer
        /// Start and End Break (⌥⌘B), the presets and Add 1 Minute (CUR-04).
        case breakCountdown
        /// Break ▸ Custom…, which opens the presenter's sheet (CUR-04).
        case customBreak
        /// Show Navigator, O (LAY-06).
        case showNavigator
        /// Search Slides…, ⌘F.
        case searchSlides
        /// Next and Previous Match, ⌘G and ⇧⌘G.
        case stepMatches
        /// View ▸ Arrangement (LAY-01, LAY-04).
        case arrangement
        /// A, P and N (LAY-02).
        case slotToggles
        /// The Notes choice (⌥⌘0 … ⌥⌘4) and Share Notes Between Build Steps (NOTES-01,
        /// NOTES-02, NOTES-14).
        case notesChoice
        /// Group Build Steps (NAV-10).
        case groupBuildSteps
        /// Format ▸ Font's Bold, Italic, Underline and Format ▸ Text (NOTES-04).
        case notesFormatting
        /// Format ▸ Font ▸ Bigger and Smaller (NOTES-05).
        case notesSize

        /// Whether the menu gives it a plain-letter shortcut, or ⇧ with an arrow, which typing
        /// uses.
        public var hasTextShortcut: Bool {
            switch self {
            case .frame, .curtain, .showPointer, .draw, .startStopTime, .resetTime, .setTimer,
                 .showNavigator, .slotToggles:
                true
            default:
                false
            }
        }

        /// What stays on under a sheet: the audience's slide and zoom (NAV-02, PRE-03).
        public var staysOnUnderSheet: Bool {
            switch self {
            case .previousSlide, .nextSlide, .firstLastSlide, .goBack, .zoom: true
            default: false
            }
        }

        /// What draw mode locks (DRAW-05).
        public var isLockedInDrawMode: Bool {
            switch self {
            case .showNavigator, .searchSlides, .stepMatches, .arrangement, .slotToggles, .notesChoice,
                 .notesSize:
                true
            default:
                false
            }
        }
    }

    public let window: Window
    public let text: TextInput
    public let isDrawing: Bool
    /// The remote's connection; always `true` in the presenter and the presentation window.
    public let isConnected: Bool
    /// Whether the remote's host sent its drawing (REM-08); always `true` elsewhere.
    public let hasDrawing: Bool

    public init(
        window: Window, text: TextInput = .none, isDrawing: Bool = false, isConnected: Bool = true, hasDrawing: Bool = true
    ) {
        self.window = window
        self.hasDrawing = window != .remote || hasDrawing
        switch window {
        case .presenter:
            self.text = text
            self.isDrawing = isDrawing
            self.isConnected = true
        case .presentation:
            // The presenter's notes and field stay in their window (NAV-01).
            self.text = text == .sheet ? .sheet : .none
            self.isDrawing = isDrawing
            self.isConnected = true
        case .remote:
            self.text = text == .sheet ? .sheet : .none
            self.isDrawing = isDrawing && hasDrawing && isConnected
            self.isConnected = isConnected
        }
    }

    public func isEnabled(_ command: Command) -> Bool {
        guard exists(command) else { return false }
        if command.hasTextShortcut, text.blocksPlainKeys { return false }
        if text == .sheet, !command.staysOnUnderSheet { return false }
        if isDrawing, command.isLockedInDrawMode { return false }
        switch command {
        case .drawingTools: return isDrawing
        case .notesFormatting: return text == .notes
        default: return true
        }
    }

    /// ⌘+ and ⌘- change the size of the notes while they are edited, else they zoom
    /// (NOTES-05, PRE-03).
    public var notesHaveSizeKeys: Bool {
        text == .notes
    }

    private func exists(_ command: Command) -> Bool {
        switch window {
        case .presenter:
            return true
        case .presentation:
            switch command {
            case .setTimer, .customBreak, .showNavigator, .searchSlides, .stepMatches, .notesFormatting:
                return false
            default:
                return true
            }
        case .remote:
            switch command {
            case .previousSlide, .nextSlide, .zoom, .startStopTime, .resetTime, .setTimer, .turnOffTimer:
                return isConnected
            case .draw, .drawingTools:
                return isConnected && hasDrawing
            case .arrangement, .slotToggles:
                return true
            default:
                return false
            }
        }
    }
}
