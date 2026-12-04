import Foundation

/// What covers the presentation instead of the slide (CUR-01). Black and white exclude
/// each other. Not persisted: every document opens without a curtain (CUR-03).
public enum Curtain: String, Sendable, Equatable, CaseIterable {
    case none, black, white

    public var isShown: Bool {
        self != .none
    }

    /// Shows `curtain`, or hides it when it is already shown. Showing one color replaces
    /// the other (B and W keys).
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

/// What the curtain button holds the audience screen with (CUR-01, CUR-05): a black or a
/// white curtain, or the frozen slide.
public enum CurtainChoice: String, Sendable, Equatable, CaseIterable {
    case black, white, freeze
}

/// The curtain with the choice its button shows (CUR-01, changed 2026-12-03): one button
/// turns the audience screen's hold on and off, with the kind shown last, a black curtain
/// until another is chosen. Only showing or choosing another kind changes it; turning it off
/// keeps it.
///
/// Also holds the break countdown (CUR-04) and the freeze (CUR-05): the audience sees a
/// curtain, a break or a frozen slide, so showing one ends the others.
public struct CurtainState: Sendable, Equatable {
    /// What covers the presentation now.
    public var shown: Curtain {
        didSet {
            if shown.isShown {
                choice = shown == .white ? .white : .black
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
                choice = .freeze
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

    /// What the curtain button shows next; a curtain or freeze shown last, else black.
    public private(set) var choice: CurtainChoice

    public init(shown: Curtain = .none) {
        self.shown = shown
        choice = shown == .white ? .white : .black
    }

    /// Whether a curtain or the freeze holds the audience screen: what the curtain button
    /// turns off. A break is not: it has its own End Break.
    public var isOn: Bool {
        shown.isShown || isFrozen
    }

    /// Turns the curtain or the freeze off: the curtain button, and the warning that says the
    /// screen is hidden or frozen (CUR-02). A break stays.
    public mutating func turnOff() {
        shown = .none
        isFrozen = false
    }

    /// The curtain button: turns the curtain or the freeze off, or shows the chosen kind.
    public mutating func toggle() {
        if isOn {
            turnOff()
        } else {
            show(choice)
        }
    }

    /// Chooses what the curtain button shows (its menu): while a curtain or the freeze is on,
    /// the new kind replaces it; otherwise it is shown next time.
    public mutating func choose(_ newChoice: CurtainChoice) {
        choice = newChoice
        if isOn { show(newChoice) }
    }

    private mutating func show(_ choice: CurtainChoice) {
        switch choice {
        case .black: shown = .black
        case .white: shown = .white
        case .freeze: isFrozen = true
        }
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
}
