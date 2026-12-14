/// How the notes slot shows the notes (NOTES-01).
public enum NotesMode: String, Codable, Sendable, CaseIterable {
    /// Rich-text notes per page (NOTES-04).
    case text
    /// Notes are half of each PDF page, as Beamer's "show notes on second screen" puts them.
    case split
    /// The PDF's own text annotations, read-only (NOTES-15).
    case embedded
}

/// Which half of each PDF page holds the notes in a split-notes deck (NOTES-02). The audience
/// sees the other half; `none` shows the whole page everywhere.
public enum NotesPosition: String, Codable, Sendable, CaseIterable {
    case none, right, left, bottom, top

    /// The position named by the PDF's keywords (NOTES-03): the first of the exact,
    /// case-sensitive keywords `SP-Right`, `SP-Left`, `SP-Top` and `SP-Bottom`.
    public init?(pdfKeywords keywords: [String]) {
        for keyword in keywords {
            switch keyword {
            case "SP-Right": self = .right
            case "SP-Left": self = .left
            case "SP-Top": self = .top
            case "SP-Bottom": self = .bottom
            default: continue
            }
            return
        }
        return nil
    }
}

/// What the notes slot shows, as one choice in the menus (NOTES-01, NOTES-02): the text
/// notes, the notes embedded in the PDF (NOTES-15), or the notes half of each PDF page. It
/// replaces the separate Notes Mode and Split Position menus; the stored mode and position
/// stay as they are (SET-02, REM-07).
public enum NotesSource: Sendable, Hashable, CaseIterable {
    case text, embedded, right, left, bottom, top

    /// The half of the page with the notes; `none` for text and embedded notes.
    public var position: NotesPosition {
        switch self {
        case .text, .embedded: .none
        case .right: .right
        case .left: .left
        case .bottom: .bottom
        case .top: .top
        }
    }

    /// ⌥⌘0 to ⌥⌘4, in the old Split Position menu's order (NOTES-02). Embedded Notes has
    /// no shortcut (NOTES-15, product-owner decision).
    public var shortcutDigit: Int? {
        switch self {
        case .text: 0
        case .embedded: nil
        case .right: 1
        case .left: 2
        case .bottom: 3
        case .top: 4
        }
    }
}

/// The notes mode and split position of a document (NOTES-01 to NOTES-03).
///
/// The two depend on each other only while the notes slot is shown:
/// choosing Split sets the position Right if it was None, choosing Text or Embedded sets
/// None, and choosing None switches to Text. Choosing a half always switches to Split.
/// With the notes slot hidden, Text and Embedded can keep a position, which still decides
/// which half the audience sees.
public struct NotesDisplay: Sendable, Equatable {
    public private(set) var mode: NotesMode
    public private(set) var position: NotesPosition

    /// Text notes on whole pages, the state before a PDF's keywords are read.
    public static let `default` = NotesDisplay(mode: .text, position: .none)

    public init(mode: NotesMode, position: NotesPosition) {
        self.mode = mode
        self.position = position
    }

    /// The state when a PDF opens (NOTES-03): Split at the keyword's position, else Embedded
    /// Notes if the PDF has any (NOTES-15), else the default. Stored per-document settings are
    /// applied afterwards and win (SET-02); text notes keep Text (`keepsTextNotes()`).
    public init(pdfKeywords keywords: [String], hasEmbeddedNotes: Bool = false) {
        if let position = NotesPosition(pdfKeywords: keywords) {
            self.init(mode: .split, position: position)
        } else if hasEmbeddedNotes {
            self.init(mode: .embedded, position: .none)
        } else {
            self = .default
        }
    }

    /// Call after opening when the document had no stored notes mode: a document with text
    /// notes stays on Text Notes even if its PDF has embedded notes, so its notes stay in
    /// view (NOTES-15).
    public mutating func keepsTextNotes() {
        if mode == .embedded { mode = .text }
    }

    /// Whether the notes slot shows half of the page (NOTES-01, NOTES-02).
    public var showsSplitNotes: Bool {
        mode == .split && position != .none
    }

    /// Whether the notes slot shows the PDF's text annotations (NOTES-15).
    public var showsEmbeddedNotes: Bool { mode == .embedded }

    /// The choice the menus show: a half only while Split has one, embedded notes in
    /// Embedded mode, text notes otherwise.
    public var source: NotesSource {
        if mode == .embedded { return .embedded }
        guard mode == .split else { return .text }
        return switch position {
        case .none: .text
        case .right: .right
        case .left: .left
        case .bottom: .bottom
        case .top: .top
        }
    }

    /// Text or embedded notes on whole pages, or Split at the chosen half, whether or not the
    /// notes slot is shown: one choice sets both, so they never disagree.
    public mutating func setSource(_ source: NotesSource) {
        mode = switch source {
        case .text: .text
        case .embedded: .embedded
        case .right, .left, .bottom, .top: .split
        }
        position = source.position
    }

    public mutating func setMode(_ newMode: NotesMode, notesShown: Bool) {
        mode = newMode
        guard notesShown else { return }
        switch newMode {
        case .text, .embedded: position = .none
        case .split where position == .none: position = .right
        case .split: break
        }
    }

    /// Choosing a half always switches to Split, also with the notes hidden, so the choice is
    /// visible. Choosing None switches to Text while the notes are shown.
    public mutating func setPosition(_ newPosition: NotesPosition, notesShown: Bool) {
        position = newPosition
        if newPosition != .none {
            mode = .split
        } else if notesShown, mode == .split {
            mode = .text
        }
    }

    /// Applies stored settings (SET-02) through the setters, position first, like the old
    /// app's `load(configuration:)`, so they are coupled while the notes are shown.
    public mutating func applyStored(mode storedMode: NotesMode?, position storedPosition: NotesPosition?, notesShown: Bool) {
        if let storedPosition { setPosition(storedPosition, notesShown: notesShown) }
        if let storedMode { setMode(storedMode, notesShown: notesShown) }
    }

    /// Call when the notes slot appears: Split without a position shows the right half.
    public mutating func notesDidShow() {
        if mode == .split, position == .none {
            position = .right
        }
    }
}
