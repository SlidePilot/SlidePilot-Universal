/// A key that changes the slide in the presenter, the presentation window and the
/// navigator sheet (NAV-01, NAV-10). The app maps the platform's key events to these.
public enum SlideKey: Sendable, Hashable, CaseIterable {
    case left, right, up, down, pageUp, pageDown, space, `return`, home, end

    /// Space and Return end a break before they change the slide (CUR-04).
    public var endsBreak: Bool {
        self == .space || self == .return
    }

    /// Keys a text field uses even without Shift, so they are left to the field while text
    /// is typed (notes, the navigator's field).
    public var isTextKey: Bool {
        switch self {
        case .space, .return, .home, .end: true
        default: false
        }
    }

    /// Whether a text field that holds typed text keeps this key: Shift with any of them
    /// selects text (NAV-10), and the text keys type or move in it.
    public func staysInTextField(shift: Bool) -> Bool {
        shift || isTextKey
    }
}

/// What a slide key does (NAV-01, NAV-10).
public enum SlideKeyCommand: Sendable, Equatable {
    case previous, next, previousFrame, nextFrame, first, last

    /// Next: → ↓ Page Down, Space and Return. Previous: ← ↑ Page Up and ⇧Space, which a
    /// clicker or a keyboard sends. With ⇧ the arrows and page keys change the frame. Home
    /// shows the first and End the last slide. Other combinations do nothing.
    public init?(key: SlideKey, shift: Bool) {
        switch (key, shift) {
        case (.left, false), (.up, false), (.pageUp, false), (.space, true): self = .previous
        case (.right, false), (.down, false), (.pageDown, false), (.space, false), (.return, false): self = .next
        case (.left, true), (.up, true), (.pageUp, true): self = .previousFrame
        case (.right, true), (.down, true), (.pageDown, true): self = .nextFrame
        case (.home, false): self = .first
        case (.end, false): self = .last
        default: return nil
        }
    }

    /// Whether this is the presenter's "next" that starts the time on its first use
    /// (TIME-05): Space and Return count like the other next-slide keys.
    public var startsTime: Bool {
        self == .next || self == .nextFrame
    }
}
