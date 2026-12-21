import Foundation

/// A time in whole milliseconds, so it is the same after it was stored (SYNC-02).
public struct SyncTimestamp: Sendable, Hashable, Comparable {
    /// Since 1970. Covers `Date.distantPast` and `Date.distantFuture`.
    static let validMilliseconds = -100_000_000_000_000...100_000_000_000_000

    public let milliseconds: Int

    /// `nil` for an impossible time.
    init?(milliseconds: Int) {
        guard Self.validMilliseconds.contains(milliseconds) else { return nil }
        self.milliseconds = milliseconds
    }

    public init(_ date: Date) {
        let value = (date.timeIntervalSince1970 * 1000).rounded()
        let range = Self.validMilliseconds
        milliseconds = value.isNaN ? range.lowerBound : Int(min(max(value, Double(range.lowerBound)), Double(range.upperBound)))
    }

    /// Rounded down, like the dates in a companion file (ISO 8601 without fractions).
    init(wholeSecondsOf date: Date) {
        self.init(Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)))
    }

    public var date: Date { Date(timeIntervalSince1970: Double(milliseconds) / 1000) }

    public static func < (first: SyncTimestamp, second: SyncTimestamp) -> Bool {
        first.milliseconds < second.milliseconds
    }
}

extension SyncTimestamp? {
    /// A missing date is older than every date.
    func isLater(than other: SyncTimestamp?) -> Bool {
        guard let self else { return false }
        return other.map { self > $0 } ?? true
    }

    func later(_ other: SyncTimestamp?) -> SyncTimestamp? {
        isLater(than: other) ? self : other
    }
}

/// When each unit of a `SyncedDeck` last changed, to decide between two changes of the same unit
/// (SYNC-02, ADR 0025). A unit without a date changed before every date. A removed unit keeps its
/// date. Strokes have none: they are added or removed, never changed.
public struct SyncChangeDates: Sendable, Equatable {
    public internal(set) var notesMode: SyncTimestamp?
    public internal(set) var notesPosition: SyncTimestamp?
    public internal(set) var groupsBuildSteps: SyncTimestamp?
    /// The notes of a page with its separate flag.
    public internal(set) var notes: [Int: SyncTimestamp] = [:]
    /// The visible canvas of a page.
    public internal(set) var backgrounds: [Int: SyncTimestamp] = [:]

    public init() {}

    /// The dates after a change from `previous` to `current` at `time`: every unit whose value
    /// differs gets that time, the others keep theirs. Without drawings there are no background dates.
    public func stamped(from previous: SyncedDeck, to current: SyncedDeck, at time: Date) -> SyncChangeDates {
        let time = SyncTimestamp(time)
        var dates = self
        if previous.notesMode != current.notesMode { dates.notesMode = time }
        if previous.notesPosition != current.notesPosition { dates.notesPosition = time }
        if previous.groupsBuildSteps != current.groupsBuildSteps { dates.groupsBuildSteps = time }
        for page in Set(previous.notes.keys).union(current.notes.keys) where previous.notes[page] != current.notes[page] {
            dates.notes[page] = time
        }
        guard let drawings = current.drawings else {
            dates.backgrounds = [:]
            return dates
        }
        let previousDrawings = previous.drawings ?? [:]
        for page in Set(previousDrawings.keys).union(drawings.keys)
        where previousDrawings.background(onPage: page) != drawings.background(onPage: page) {
            dates.backgrounds[page] = time
        }
        return dates
    }

    var hasValidPages: Bool {
        notes.keys.allSatisfy(SyncedDeck.validPages.contains) && backgrounds.keys.allSatisfy(SyncedDeck.validPages.contains)
    }
}

extension [Int: SyncedPageDrawing] {
    func background(onPage page: Int) -> CanvasBackground { self[page]?.background ?? .transparent }
}
