import CryptoKit
import Foundation

/// The part of a companion entry that syncs between devices (SYNC-02, ADR 0025), in a canonical
/// form: two devices with the same data have equal values, also when one of them holds the unrounded
/// strokes of an open document and the other the rounded ones of a file or record.
///
/// Holds the user's notes: never log it.
public struct SyncedDeck: Sendable, Equatable {
    /// Page indexes that can occur; anything else is damaged data.
    static let validPages = 0..<100_000

    /// The settings that sync (`DocumentSettings.syncedKeys`) in their canonical form, by name.
    /// A missing one is "not saved for this document", as in `DocumentSettings`.
    public let settings: [String: JSONValue]
    /// By page index, independent of the PDF's page count (NOTES-10). No page is empty.
    public let notes: [Int: SyncedPageNotes]
    /// By page index; no page is empty. `nil` if the device does not carry drawings because Save
    /// drawings is off (DRAW-06), which says nothing about the drawings of other devices.
    public private(set) var drawings: [Int: SyncedPageDrawing]?
    /// In whole seconds, as the companion file stores it.
    public let lastOpened: SyncTimestamp

    /// Settings that do not sync are left out.
    init(
        settings: [String: JSONValue],
        notes: [Int: SyncedPageNotes] = [:], drawings: [Int: SyncedPageDrawing]? = [:], lastOpened: SyncTimestamp
    ) {
        self.settings = settings.filter { DocumentSettings.syncedKeys.contains($0.key) }
        self.notes = notes.filter { !$0.value.isEmpty }
        self.drawings = drawings?.filter { !$0.value.isEmpty }
        self.lastOpened = SyncTimestamp(wholeSecondsOf: lastOpened.date)
    }

    /// `nil` if the entry has data that this form cannot hold: notes in another format than RTF, or
    /// impossible page indexes or points, or a setting that cannot be encoded. Such an entry must not
    /// sync, or that data would be lost.
    public init?(_ entry: CompanionEntry, includingDrawings: Bool) {
        guard let settings = entry.settings.syncedValues() else { return nil }
        var notes: [Int: SyncedPageNotes] = [:]
        if let stored = entry.notes {
            guard stored.format == .rtf else { return nil }
            for page in Set(stored.pages.indices).union(stored.separatePages) {
                let text = stored.pages.indices.contains(page) ? stored.pages[page] : Data()
                notes[page] = SyncedPageNotes(text: text, isSeparate: stored.separatePages.contains(page))
            }
        }
        var drawings: [Int: SyncedPageDrawing]?
        if includingDrawings {
            guard let synced = Self.pages(of: entry.drawings) else { return nil }
            drawings = synced
        }
        self.init(settings: settings, notes: notes, drawings: drawings, lastOpened: SyncTimestamp(wholeSecondsOf: entry.lastOpened))
        guard hasValidPages else { return nil }
    }

    /// `nil` if a stroke has impossible values.
    static func pages(of drawings: CompanionDrawings?) -> [Int: SyncedPageDrawing]? {
        var pages: [Int: SyncedPageDrawing] = [:]
        for (page, drawing) in drawings?.pages ?? [:] {
            guard let synced = SyncedPageDrawing(drawing) else { return nil }
            pages[page] = synced
        }
        return pages
    }

    var hasValidPages: Bool {
        notes.keys.allSatisfy(Self.validPages.contains) && (drawings ?? [:]).keys.allSatisfy(Self.validPages.contains)
    }

    /// Whether there are notes or drawings, so that joining with other data needs care (ADR 0025,
    /// "Asking before joining"). The same as `CompanionEntry.holdsUserContent`.
    public var hasNotesOrDrawings: Bool {
        notes.values.contains { !$0.text.isEmpty } || drawings?.isEmpty == false
    }

    /// Whether there is anything to sync, or anything left after a deletion: a synced setting, a
    /// note with text or the separate flag, or a stroke or background on a page (`init` drops empty
    /// pages). `lastOpened` alone gives an entry no record.
    var hasContent: Bool {
        !settings.isEmpty || !notes.isEmpty || drawings?.isEmpty == false
    }

    /// SET-03 for a record: no notes or drawings, not opened anywhere for 12 months.
    func isExpired(at date: Date) -> Bool {
        CompanionEntry.isExpired(holdsUserContent: hasNotesOrDrawings, lastOpened: lastOpened.date, at: date)
    }

    /// The same content of a device that does not carry drawings.
    func withoutDrawings() -> SyncedDeck {
        var deck = self
        deck.drawings = nil
        return deck
    }

    /// `entry` with this content. Everything that does not sync stays as it is (also the settings
    /// whose row in `DocumentSettings.CodingKeys.reach` says `syncs: false`), and so does all that
    /// already has this content: an unchanged page keeps its unrounded strokes, so an open document
    /// does not see it as changed. Without drawings the entry keeps its own.
    ///
    /// Returns an entry that must not sync (see `init`) unchanged.
    public func applied(to entry: CompanionEntry) -> CompanionEntry {
        guard let current = SyncedDeck(entry, includingDrawings: true) else { return entry }
        var entry = entry
        entry.settings = entry.settings.replacingSynced(with: settings)
        if lastOpened != current.lastOpened { entry.lastOpened = lastOpened.date }
        if notes != current.notes {
            let count = max(entry.notes?.pages.count ?? 0, (notes.keys.max() ?? -1) + 1)
            entry.notes = CompanionNotes(
                format: .rtf, pages: (0..<count).map { notes[$0]?.text ?? Data() },
                separatePages: Set(notes.filter(\.value.isSeparate).keys)
            )
        }
        if let drawings, drawings != current.drawings {
            var pages: [Int: PageDrawing] = [:]
            for (page, drawing) in drawings {
                let stored = drawing == current.drawings?[page] ? entry.drawings?.pages[page] : nil
                pages[page] = stored ?? drawing.pageDrawing
            }
            entry.drawings = pages.isEmpty ? nil : CompanionDrawings(pages: pages)
        }
        return entry
    }
}

/// The notes of a page and whether its frame shares them (NOTES-14). They sync as one unit.
public struct SyncedPageNotes: Sendable, Equatable {
    /// RTF, compared by its bytes, as Core cannot read it.
    public let text: Data
    public let isSeparate: Bool

    var isEmpty: Bool { text.isEmpty && !isSeparate }

    init(text: Data = Data(), isSeparate: Bool = false) {
        self.text = text
        self.isSeparate = isSeparate
    }
}

/// The drawing of a page as its two canvases. `PageDrawing` stores them as visible and hidden, so
/// there a switch of the background moves all strokes; here it changes only `background`.
public struct SyncedPageDrawing: Sendable, Equatable {
    public let background: CanvasBackground
    /// Each stroke occurs once per canvas (see `SyncedStroke.identity`).
    public let slideStrokes: [SyncedStroke]
    public let whiteStrokes: [SyncedStroke]

    var isEmpty: Bool { slideStrokes.isEmpty && whiteStrokes.isEmpty && background == .transparent }

    init(background: CanvasBackground = .transparent, slideStrokes: [SyncedStroke] = [], whiteStrokes: [SyncedStroke] = []) {
        self.background = background
        self.slideStrokes = Self.unique(slideStrokes)
        self.whiteStrokes = Self.unique(whiteStrokes)
    }

    /// `nil` if a stroke has impossible values.
    init?(_ drawing: PageDrawing) {
        func synced(_ canvas: CanvasBackground) -> [SyncedStroke]? {
            let strokes = drawing.strokes(on: canvas)
            let synced = strokes.compactMap { SyncedStroke($0) }
            return synced.count == strokes.count ? synced : nil
        }
        guard let slide = synced(.transparent), let white = synced(.white) else { return nil }
        self.init(background: drawing.background, slideStrokes: slide, whiteStrokes: white)
    }

    var pageDrawing: PageDrawing {
        let slide = slideStrokes.map(\.drawingStroke)
        let white = whiteStrokes.map(\.drawingStroke)
        return switch background {
        case .transparent: PageDrawing(strokes: slide, background: .transparent, hiddenStrokes: white)
        case .white: PageDrawing(strokes: white, background: .white, hiddenStrokes: slide)
        }
    }

    private static func unique(_ strokes: [SyncedStroke]) -> [SyncedStroke] {
        guard strokes.count > 1 else { return strokes }
        var identities: Set<SyncedStroke.Identity> = []
        return strokes.filter { identities.insert($0.identity).inserted }
    }
}

/// A stroke as the integers that `CompanionDrawings` stores.
public struct SyncedStroke: Sendable, Equatable {
    /// SHA-256 of the stored values. A stroke never changes after it was drawn, so this is its
    /// identity on every device. Derived when needed; not part of any file or record.
    public struct Identity: Sendable, Hashable {
        let digest: Data
    }

    /// Red, green, blue and alpha, times `CompanionDrawings.colorScale`.
    let color: [Int]
    /// x0, y0, x1, y1, …, times `CompanionDrawings.pointScale`.
    let points: [Int]

    /// Far beyond any page, and exact when converted to a stored value and back.
    static let validValues = -1_000_000_000_000...1_000_000_000_000

    /// `nil` if a value is not a number or impossibly large.
    init?(_ stroke: DrawingStroke) {
        func integers(_ values: [Double], _ scale: Double) -> [Int]? {
            var result: [Int] = []
            result.reserveCapacity(values.count)
            for value in values {
                // The rounding of `CompanionDrawings`. NaN and infinity have no exact integer.
                guard let integer = Int(exactly: (value * scale).rounded()), Self.validValues.contains(integer) else { return nil }
                result.append(integer)
            }
            return result
        }
        // A highlighter stroke has a fully transparent color, as in the companion file (#300).
        let color = stroke.storedColor
        guard let channels = integers([color.red, color.green, color.blue, color.alpha], CompanionDrawings.colorScale),
              let points = integers(stroke.points.flatMap { [$0.x, $0.y] }, CompanionDrawings.pointScale)
        else { return nil }
        self.color = channels
        self.points = points
    }

    public var identity: Identity {
        // The color always has four values, so the sequence is unambiguous.
        var bytes = Data(capacity: (color.count + points.count) * MemoryLayout<Int64>.size)
        for value in color + points {
            withUnsafeBytes(of: Int64(value).littleEndian) { bytes.append(contentsOf: $0) }
        }
        return Identity(digest: Data(SHA256.hash(data: bytes)))
    }

    var drawingStroke: DrawingStroke {
        let channels = color.map { Double($0) / CompanionDrawings.colorScale }
        let values = points.map { Double($0) / CompanionDrawings.pointScale }
        return DrawingStroke(
            storedColor: StrokeColor(red: channels[0], green: channels[1], blue: channels[2], alpha: channels[3]),
            points: stride(from: 0, to: values.count, by: 2).map { RelativePoint(x: values[$0], y: values[$0 + 1]) },
            toolName: nil
        )
    }
}
