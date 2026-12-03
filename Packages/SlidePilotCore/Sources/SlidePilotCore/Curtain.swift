import Foundation

/// What covers the presentation instead of the slide (CUR-01). Black and white exclude
/// each other. Not persisted: every document opens without a curtain (CUR-03).
public enum Curtain: String, Sendable, Equatable, CaseIterable {
    case none, black, white

    public var isShown: Bool {
        self != .none
    }

    /// Shows `curtain`, or hides it when it is already shown. Showing one color replaces
    /// the other, like the old app's B and W keys.
    public mutating func toggle(_ curtain: Curtain) {
        self = self == curtain ? .none : curtain
    }

    /// Shows `curtain` or hides it, for a checkable menu item or toolbar button. Hiding a
    /// color that is not shown changes nothing.
    public mutating func set(_ curtain: Curtain, shown: Bool) {
        if shown {
            self = curtain
        } else if self == curtain {
            self = .none
        }
    }
}

/// The curtain with the color its button shows (CUR-01, changed 2026-11-25): one button
/// shows and hides the curtain in the color shown last, black until white is chosen. Only
/// choosing the other color changes it; hiding the curtain keeps it.
///
/// Also holds the break countdown (CUR-04) and the freeze (CUR-05): the audience sees a
/// curtain, a break or a frozen slide, so showing one ends the others.
public struct CurtainState: Sendable, Equatable {
    /// What covers the presentation now.
    public var shown: Curtain {
        didSet {
            if shown.isShown {
                color = shown
                breakCountdown = nil
                isFrozen = false
            }
        }
    }

    /// The break shown instead of the slide; `nil` without one (CUR-04).
    public var breakCountdown: BreakCountdown? {
        didSet {
            if breakCountdown != nil {
                shown = .none
                isFrozen = false
            }
        }
    }

    /// Whether the audience keeps seeing the slide as it was when the freeze began, while
    /// the presenter goes on (CUR-05). Which slide that is, is the app's: it knows the page,
    /// the zoom and the drawing.
    public var isFrozen = false {
        didSet {
            if isFrozen {
                shown = .none
                breakCountdown = nil
            }
        }
    }

    /// Whether the audience sees something other than the presenter's current slide: a
    /// curtain, a break or a frozen slide.
    public var holdsAudience: Bool {
        shown.isShown || breakCountdown != nil || isFrozen
    }

    /// Freezes the audience screen or ends the freeze (the F key, CUR-05).
    public mutating func toggleFreeze() {
        isFrozen.toggle()
    }

    /// The color the button shows next: `.black` or `.white`, never `.none`.
    public private(set) var color: Curtain

    public init(shown: Curtain = .none) {
        self.shown = shown
        color = shown.isShown ? shown : .black
    }

    /// What one press of the curtain button shows: the remembered color, or no curtain
    /// while one is shown. The remote asks the host for it (REM-07).
    public var toggled: Curtain {
        shown.isShown ? .none : color
    }

    /// The curtain button: shows the remembered color or hides the curtain.
    public mutating func toggle() {
        shown = toggled
    }

    /// Ends the break (CUR-04); returns whether one was shown.
    public mutating func endBreak() -> Bool {
        guard breakCountdown != nil else { return false }
        breakCountdown = nil
        return true
    }

    /// Ends the break if it has reached 0:00, so a clicker's slide keys can go on from there
    /// (CUR-04); returns whether it did.
    public mutating func endFinishedBreak(at now: Date = Date()) -> Bool {
        guard breakCountdown?.isFinished(at: now) == true else { return false }
        return endBreak()
    }

    /// Chooses the curtain's color without showing or hiding it (the Mac's color menu,
    /// product-owner decision 2026-11-25): a shown curtain changes to the new color, a hidden
    /// one shows it next time. `.none` changes nothing.
    public mutating func setColor(_ newColor: Curtain) {
        guard newColor.isShown else { return }
        color = newColor
        if shown.isShown { shown = newColor }
    }
}
