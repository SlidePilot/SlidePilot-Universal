/// What a slot of the presenter layout shows (LAY-01).
public enum PresenterSlot: String, Codable, Sendable, CaseIterable {
    case current
    case next
    case notes
}

/// How the visible slots are arranged (LAY-01).
///
/// - `single`: slot 1 fills the window.
/// - `double`: slot 1 left, slot 2 right.
/// - `tripleLeft`: slot 3 large on the left, slots 1 and 2 stacked on the right.
/// - `tripleRight`: slots 1 and 2 stacked on the left, slot 3 large on the right.
public enum PresenterArrangement: String, Codable, Sendable, CaseIterable {
    case single
    case double
    case tripleLeft
    case tripleRight

    public var slotCount: Int {
        switch self {
        case .single: 1
        case .double: 2
        case .tripleLeft, .tripleRight: 3
        }
    }

    /// Whether a separator splits the window into a leading and a trailing column (LAY-03).
    public var hasSeparator: Bool { self != .single }

    /// The slot indices from leading to trailing and top to bottom, as the slots appear in
    /// the window: in `tripleLeft` the large slot 3 comes first (LAY-04).
    public var slotIndicesInVisualOrder: [Int] {
        switch self {
        case .single: [0]
        case .double: [0, 1]
        case .tripleLeft: [2, 0, 1]
        case .tripleRight: [0, 1, 2]
        }
    }

    /// Where the slot at `index` appears in the window, to name it in the slot pickers
    /// (LAY-04). `nil` for a hidden slot. While the window stacks the columns
    /// (`PresenterSplit.stacksVertically`), the columns become rows and the pair of small
    /// slots sits side by side, so the leading column is on top.
    public func place(ofSlotAt index: Int, stacked: Bool = false) -> PresenterSlotPlace? {
        if stacked {
            return switch (self, index) {
            case (.single, 0): .whole
            case (.double, 0): .top
            case (.double, 1): .bottom
            case (.tripleLeft, 0): .bottomLeft
            case (.tripleLeft, 1): .bottomRight
            case (.tripleLeft, 2): .top
            case (.tripleRight, 0): .topLeft
            case (.tripleRight, 1): .topRight
            case (.tripleRight, 2): .bottom
            default: nil
            }
        }
        return switch (self, index) {
        case (.single, 0): .whole
        case (.double, 0): .left
        case (.double, 1): .right
        case (.tripleLeft, 0): .topRight
        case (.tripleLeft, 1): .bottomRight
        case (.tripleLeft, 2): .left
        case (.tripleRight, 0): .topLeft
        case (.tripleRight, 1): .bottomLeft
        case (.tripleRight, 2): .right
        default: nil
        }
    }

    /// The share of the width the leading column gets before the separator is moved.
    /// The large slot gets 60 %.
    var defaultLeadingFraction: Double {
        switch self {
        case .single, .double, .tripleLeft: 0.6
        case .tripleRight: 0.4
        }
    }

    /// The share of the height the top row gets before the separator is moved while the
    /// window stacks the columns: equal rows.
    static let defaultStackedLeadingFraction = 0.5
}

/// Where a visible slot appears in the window (LAY-04).
public enum PresenterSlotPlace: Sendable, CaseIterable {
    case whole
    case left, right
    case top, bottom
    case topLeft, topRight
    case bottomLeft, bottomRight
}

/// The presenter layout: arrangement, slot order and separator positions (LAY-01 to LAY-03).
///
/// `slots` always holds every `PresenterSlot` once; the first `arrangement.slotCount` are
/// visible, the rest are hidden. Hiding and showing a slot keeps the remembered triple
/// arrangement and slot position (LAY-02).
public struct PresenterLayout: Sendable, Equatable {
    public private(set) var arrangement: PresenterArrangement
    public private(set) var slots: [PresenterSlot]
    /// The triple arrangement before a slot was hidden from it.
    private var previousTriple: PresenterArrangement?
    /// The slot index of the most recently hidden slot. Only one is kept.
    private var previousPosition: [PresenterSlot: Int]
    /// The leading column's share of the width per arrangement (LAY-03).
    private var leadingFractions: [PresenterArrangement: Double]
    /// The top row's share of the height per arrangement while the window stacks the
    /// columns (`PresenterSplit.stacksVertically`). Kept apart from `leadingFractions`, so
    /// moving the separator in portrait leaves the side-by-side columns as they are.
    private var stackedLeadingFractions: [PresenterArrangement: Double]

    /// The default: current slide and next slide side by side, notes hidden.
    public static let `default` = PresenterLayout(arrangement: .double)

    public init(arrangement: PresenterArrangement, slots: [PresenterSlot] = [.current, .next, .notes]) {
        self.arrangement = arrangement
        self.slots = Self.isValid(slots) ? slots : [.current, .next, .notes]
        previousTriple = nil
        previousPosition = [:]
        leadingFractions = [:]
        stackedLeadingFractions = [:]
    }

    /// The slots on screen, in slot order.
    public var visibleSlots: [PresenterSlot] {
        Array(slots.prefix(arrangement.slotCount))
    }

    public func isVisible(_ slot: PresenterSlot) -> Bool {
        visibleSlots.contains(slot)
    }

    /// Changes the arrangement and keeps the slot order (old `setLayoutConfigurationType`).
    public mutating func setArrangement(_ newArrangement: PresenterArrangement) {
        arrangement = newArrangement
    }

    /// Shows or hides `slot`. Showing a visible slot or hiding a hidden one does nothing.
    public mutating func setVisible(_ slot: PresenterSlot, _ isVisible: Bool) {
        guard isVisible != self.isVisible(slot) else { return }
        if isVisible {
            show(slot)
        } else {
            hide(slot)
        }
    }

    public mutating func toggle(_ slot: PresenterSlot) {
        setVisible(slot, !isVisible(slot))
    }

    /// Puts `slot` at `position` and the slot that was there where `slot` was, like dropping a
    /// slide symbol on a slot in the old layout editor (`moveSlide(_:to:swap: true)`). A slot
    /// that was hidden becomes visible and the replaced one hidden (LAY-04).
    public mutating func setSlot(_ slot: PresenterSlot, at position: Int) {
        guard slots.indices.contains(position) else { return }
        move(slot, to: position, swap: true)
    }

    /// The leading column's share of the width in `arrangement`, between 0 and 1. With
    /// `stacked`, the share of the height of the top row, which the leading column becomes
    /// while the window stacks the columns; both rows are equal until the separator is moved.
    public func leadingFraction(in arrangement: PresenterArrangement, stacked: Bool = false) -> Double {
        if stacked {
            return stackedLeadingFractions[arrangement] ?? PresenterArrangement.defaultStackedLeadingFraction
        }
        return leadingFractions[arrangement] ?? arrangement.defaultLeadingFraction
    }

    /// Stores the separator position of `arrangement`, clamped to 0…1. The side-by-side and
    /// the stacked position are stored separately.
    public mutating func setLeadingFraction(
        _ fraction: Double, in arrangement: PresenterArrangement, stacked: Bool = false
    ) {
        guard fraction.isFinite, arrangement.hasSeparator else { return }
        let clamped = min(max(fraction, 0), 1)
        if stacked {
            stackedLeadingFractions[arrangement] = clamped
        } else {
            leadingFractions[arrangement] = clamped
        }
    }

    // MARK: - Old hide/show logic (LayoutConfiguration.swift:72-156)

    private mutating func hide(_ slot: PresenterSlot) {
        guard let origin = slots.firstIndex(of: slot) else { return }
        previousPosition = [slot: origin]
        switch arrangement {
        case .tripleLeft:
            previousTriple = arrangement
            arrangement = .double
            moveToEnd(from: origin)
            // The stacked slots 1 and 2 are on the right in tripleLeft; swapping them keeps
            // the remaining slots on their side.
            slots.swapAt(0, 1)
        case .tripleRight:
            previousTriple = arrangement
            arrangement = .double
            moveToEnd(from: origin)
        case .double:
            arrangement = .single
            moveToEnd(from: origin)
        case .single:
            // The window is never empty: hiding the only slot shows the current slide instead,
            // and hiding the current slide when it is the only one does nothing.
            if slots.first != .current {
                moveToEnd(from: origin)
                move(.current, to: 0, swap: true)
            }
        }
    }

    private mutating func show(_ slot: PresenterSlot) {
        switch arrangement {
        case .single:
            arrangement = .double
            if let position = previousPosition[slot], position <= 1 {
                move(slot, to: position, swap: false)
            } else {
                move(slot, to: 1, swap: false)
            }
        case .double:
            arrangement = previousTriple ?? .tripleLeft
            if arrangement == .tripleLeft {
                slots.swapAt(0, 1)
            }
            if let position = previousPosition[slot], position <= 2 {
                move(slot, to: position, swap: false)
            } else {
                move(slot, to: 1, swap: false)
            }
        case .tripleLeft, .tripleRight:
            break
        }
    }

    private mutating func moveToEnd(from index: Int) {
        slots.append(slots.remove(at: index))
    }

    /// Moves `slot` to `target`, either by swapping with the slot there or by inserting it
    /// and shifting the others (old `moveSlide(_:to:swap:)`).
    private mutating func move(_ slot: PresenterSlot, to target: Int, swap: Bool) {
        guard let origin = slots.firstIndex(of: slot) else { return }
        if swap {
            slots.swapAt(origin, target)
        } else {
            slots.insert(slots.remove(at: origin), at: target)
        }
    }

    private static func isValid(_ slots: [PresenterSlot]) -> Bool {
        slots.count == PresenterSlot.allCases.count && Set(slots) == Set(PresenterSlot.allCases)
    }
}

extension PresenterLayout: Codable {
    private enum CodingKeys: String, CodingKey {
        case arrangement, slots, previousTriple, previousPosition, leadingFractions, stackedLeadingFractions
    }

    /// Decodes leniently: a stored layout from a later version or a damaged one falls back
    /// to defaults per field instead of failing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let arrangement = (try? container.decode(PresenterArrangement.self, forKey: .arrangement)) ?? .double
        let slots = (try? container.decode([PresenterSlot].self, forKey: .slots)) ?? []
        self.init(arrangement: arrangement, slots: slots)
        let triple = try? container.decode(PresenterArrangement.self, forKey: .previousTriple)
        previousTriple = triple?.slotCount == 3 ? triple : nil
        let positions = (try? container.decode([PresenterSlot: Int].self, forKey: .previousPosition)) ?? [:]
        previousPosition = positions.filter { slots.indices.contains($0.value) }
        let fractions = (try? container.decode([PresenterArrangement: Double].self, forKey: .leadingFractions)) ?? [:]
        for (arrangement, fraction) in fractions {
            setLeadingFraction(fraction, in: arrangement)
        }
        // Missing in layouts stored before the stacked separator could be moved.
        let stacked = (try? container.decode([PresenterArrangement: Double].self, forKey: .stackedLeadingFractions)) ?? [:]
        for (arrangement, fraction) in stacked {
            setLeadingFraction(fraction, in: arrangement, stacked: true)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(arrangement, forKey: .arrangement)
        try container.encode(slots, forKey: .slots)
        try container.encodeIfPresent(previousTriple, forKey: .previousTriple)
        try container.encode(previousPosition, forKey: .previousPosition)
        try container.encode(leadingFractions, forKey: .leadingFractions)
        try container.encode(stackedLeadingFractions, forKey: .stackedLeadingFractions)
    }
}

/// Separator limits of the presenter layout (LAY-03).
public enum PresenterSplit {
    /// Each column is at least this wide.
    public static let minimumColumnWidth: Double = 300

    /// Each row of the stacked columns is at least this tall, or a quarter of a window too
    /// short for two such rows, so neither row can be dragged away.
    public static let minimumRowHeight: Double = 150

    /// Whether two columns fit side by side in `width` points.
    public static func fitsSideBySide(width: Double, separatorWidth: Double = 0) -> Bool {
        width - separatorWidth >= 2 * minimumColumnWidth
    }

    /// Whether the iPad stacks the columns vertically: when they do not fit side by side, or
    /// in a portrait window, where stacked slides are about twice as large. The stored
    /// arrangement and side-by-side separator position stay unchanged.
    public static func stacksVertically(width: Double, height: Double, separatorWidth: Double = 0) -> Bool {
        !fitsSideBySide(width: width, separatorWidth: separatorWidth) || height > width
    }

    /// The leading column's width for `fraction` of `width`, keeping both columns at least
    /// `minimumColumnWidth` wide where possible.
    public static func leadingWidth(fraction: Double, width: Double, separatorWidth: Double = 0) -> Double {
        let available = max(width - separatorWidth, 0)
        guard available >= 2 * minimumColumnWidth else { return available * min(max(fraction, 0), 1) }
        return min(max(available * fraction, minimumColumnWidth), available - minimumColumnWidth)
    }

    /// The fraction stored for a separator dragged to `leadingWidth`.
    public static func fraction(leadingWidth: Double, width: Double, separatorWidth: Double = 0) -> Double {
        let available = width - separatorWidth
        guard available > 0 else { return 0.5 }
        let clamped = self.leadingWidth(fraction: leadingWidth / available, width: width, separatorWidth: separatorWidth)
        return clamped / available
    }

    /// The top row's height for `fraction` of `height` while the columns are stacked,
    /// keeping both rows at least `minimumRowHeight` tall (a quarter in a short window).
    public static func topHeight(fraction: Double, height: Double, separatorWidth: Double = 0) -> Double {
        let available = max(height - separatorWidth, 0)
        let minimum = min(minimumRowHeight, available / 4)
        guard fraction.isFinite else { return available / 2 }
        return min(max(available * fraction, minimum), available - minimum)
    }

    /// The fraction stored for a stacked separator dragged to `topHeight`.
    public static func fraction(topHeight: Double, height: Double, separatorWidth: Double = 0) -> Double {
        let available = height - separatorWidth
        guard available > 0 else { return 0.5 }
        let clamped = self.topHeight(fraction: topHeight / available, height: height, separatorWidth: separatorWidth)
        return clamped / available
    }
}

/// Space around each slot of the presenter (LAY-04). Global, not per document (LAY-05). The
/// raw values are the `layoutPadding` user default in points (kept from SlidePilot 1).
public enum LayoutPadding: Int, Sendable, CaseIterable {
    case none = 0
    case small = 15
    case normal = 30

    public static let `default` = LayoutPadding.normal

    public var points: Double { Double(rawValue) }

    /// The padding in draw mode (DRAW-12): on an iPhone at most `small`, so the slide gets the
    /// room; elsewhere the setting.
    public func whileDrawing(onPhone isPhone: Bool) -> LayoutPadding {
        guard isPhone, self != .none else { return self }
        return .small
    }

    /// The space to leave inside a safe area whose inset on that edge is `inset`, when the
    /// margin counts from the screen edge: the larger of the two wins, they do not add up.
    public func points(insideSafeAreaInset inset: Double) -> Double {
        max(0, points - inset)
    }
}

// Encodes dictionaries keyed by these enums as JSON objects instead of key-value arrays.
extension PresenterSlot: CodingKeyRepresentable {}
extension PresenterArrangement: CodingKeyRepresentable {}
