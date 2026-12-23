import Foundation
import Observation

/// A device that draws on a document (ADR 0024).
public enum DrawingSource: Sendable, Hashable {
    /// The device that holds the document.
    case local
    /// A remote controller (REM-08), with one id per connection, chosen by the app.
    case remote(UUID)
}

/// The stroke being drawn right now, before it is added to the page. Read-only views show
/// it live, so the audience sees the line while it is drawn (DRAW-01).
public struct LiveStroke: Sendable, Hashable {
    public var page: Int
    public var stroke: DrawingStroke

    public init(page: Int, stroke: DrawingStroke) {
        self.page = page
        self.stroke = stroke
    }
}

/// What one step of a page's undo history did, so the app can name it in the Edit menu
/// ("Undo Drawing", DRAW-08).
public enum DrawingChange: Sendable, Hashable {
    /// A stroke was added.
    case stroke
    /// All strokes were removed (DRAW-04).
    case clear
    /// The slide or the white canvas was shown; each keeps its own strokes (DRAW-04).
    case background
}

/// The drawings of one document and the draw mode (DRAW-01 to DRAW-08).
///
/// The single source of truth for every surface (ADR 0016): the editable canvas (Mac layer,
/// iPad PencilKit) writes here, and the read-only views (presentation, next-slide preview,
/// thumbnails) render from here. Each page has its own undo history, so undo only ever
/// changes the visible slide (DRAW-08).
///
/// Several sources can draw at the same time (ADR 0024): this device and remote controllers,
/// each with its own draw mode, color and stroke in progress. The drawings and the undo
/// histories are shared. The calls without a source act for `.local`.
@MainActor
@Observable
public final class DocumentDrawings {
    /// The sources in draw mode.
    public private(set) var drawingSources: Set<DrawingSource> = []

    /// Whether this device's own draw mode is on (DRAW-01). It locks the layout (DRAW-05);
    /// remote controllers never change it.
    public var isDrawing: Bool { drawingSources.contains(.local) }

    /// Whether any source is in draw mode. The undo histories live that long (DRAW-08), and
    /// so do the drawings without "Save drawings" (DRAW-06).
    public var isInDrawSession: Bool { !drawingSources.isEmpty }

    /// What this device's new strokes are drawn with: a pen color or the highlighter
    /// (DRAW-03); the black pen when a document opens.
    public private(set) var ink: DrawingInk = .pen(.black)

    /// The entry used before the current one, for the Apple Pencil "switch to last used"
    /// action (DRAW-11). Pen and highlighter are entries of one list, so the action also
    /// switches between them.
    public private(set) var previousInk: DrawingInk?

    /// "Save drawings" (DRAW-06). Off: the drawings of all slides are deleted when the draw
    /// session ends. On: drawings stay per page. Slides can change while drawing either way
    /// (NAV-04, #297). The app sets it from `AppSettings.savesDrawings`.
    public var keepsDrawings = false

    /// The drawings by page index. Pages without an entry have an empty drawing. May hold
    /// pages beyond the PDF's page count after a reload made the deck shorter (DOC-08).
    public private(set) var pages: [Int: PageDrawing] = [:] {
        didSet {
            if pages != oldValue {
                onPagesChange?(pages)
            }
        }
    }

    /// Called after every change of `pages`, so the app can store them (DRAW-07).
    @ObservationIgnored public var onPagesChange: ((_ pages: [Int: PageDrawing]) -> Void)?

    /// The strokes in progress, at most one per source.
    public private(set) var liveStrokes: [DrawingSource: LiveStroke] = [:]

    /// This device's own stroke in progress, `nil` when no pen or mouse is down.
    public var liveStroke: LiveStroke? { liveStrokes[.local] }

    private var histories: [Int: PageHistory] = [:]

    public init() {}

    // MARK: - Draw mode

    /// Turns this device's draw mode on (DRAW-01).
    public func startDrawing() {
        startDrawing(source: .local)
    }

    /// Turns this device's draw mode off (DRAW-01).
    public func stopDrawing() {
        stopDrawing(source: .local)
    }

    /// `source` starts to draw. The first one begins the draw session, without "Save
    /// drawings" on clean slides (DRAW-06).
    public func startDrawing(source: DrawingSource) {
        let isFirst = drawingSources.isEmpty
        guard drawingSources.insert(source).inserted, isFirst else { return }
        resetForDrawSession()
    }

    /// `source` stops drawing, which drops its stroke in progress. The last one ends the draw
    /// session: without "Save drawings" the drawings of every slide drawn on are deleted
    /// (DRAW-06), and the undo history always ends (DRAW-08).
    public func stopDrawing(source: DrawingSource) {
        guard drawingSources.remove(source) != nil else { return }
        cancelLiveStroke(source: source)
        guard drawingSources.isEmpty else { return }
        resetForDrawSession()
    }

    // MARK: - Color

    /// Chooses what new strokes are drawn with (DRAW-03).
    public func selectInk(_ newInk: DrawingInk) {
        guard newInk != ink else { return }
        previousInk = ink
        ink = newInk
    }

    /// Switches to the previously used entry (DRAW-11). Does nothing before a second one
    /// was used.
    public func switchToPreviousInk() {
        guard let previousInk else { return }
        selectInk(previousInk)
    }

    // MARK: - Reading

    public func drawing(onPage page: Int) -> PageDrawing {
        pages[page] ?? PageDrawing()
    }

    /// The strokes in progress of every source on `page`, bottom to top: the remote
    /// controllers in a fixed order, then this device's own.
    public func liveStrokes(onPage page: Int) -> [DrawingStroke] {
        liveStrokes(onPage: page, excluding: nil)
    }

    public func liveStrokesWithoutOwn(onPage page: Int) -> [DrawingStroke] {
        liveStrokes(onPage: page, excluding: .local)
    }

    private func liveStrokes(onPage page: Int, excluding excluded: DrawingSource?) -> [DrawingStroke] {
        liveStrokes
            .filter { $0.value.page == page && $0.key != excluded }
            .sorted { $0.key.stackingKey < $1.key.stackingKey }
            .map(\.value.stroke)
    }

    // MARK: - Editing

    /// Starts showing this device's stroke in progress on `page`, in its current ink.
    public func beginLiveStroke(onPage page: Int, at points: [RelativePoint]) {
        beginLiveStroke(onPage: page, at: points, ink: ink, source: .local)
    }

    /// Adds points to this device's stroke in progress.
    public func extendLiveStroke(with points: [RelativePoint]) {
        extendLiveStroke(with: points, source: .local)
    }

    /// Drops this device's stroke in progress, e.g. when a second finger touches the screen.
    public func cancelLiveStroke() {
        cancelLiveStroke(source: .local)
    }

    /// Adds this device's stroke in progress to its page. Returns the page when something
    /// changed.
    @discardableResult
    public func commitLiveStroke() -> Int? {
        commitLiveStroke(source: .local)
    }

    /// Starts showing a stroke in progress of `source` on `page`. One that `source` has not
    /// ended yet is dropped.
    public func beginLiveStroke(onPage page: Int, at points: [RelativePoint], ink: DrawingInk, source: DrawingSource) {
        liveStrokes[source] = LiveStroke(page: page, stroke: DrawingStroke(ink: ink, points: points))
    }

    /// Adds points to the stroke in progress of `source`. Points can still arrive after it was
    /// cancelled; checking first keeps them from updating the views in vain.
    public func extendLiveStroke(with points: [RelativePoint], source: DrawingSource) {
        guard !points.isEmpty, liveStrokes[source] != nil else { return }
        liveStrokes[source]?.stroke.points += points
    }

    /// Drops the stroke in progress of `source`.
    public func cancelLiveStroke(source: DrawingSource) {
        cancelLiveStrokes { key, _ in key == source }
    }

    /// Adds the stroke in progress of `source` to its page. Returns the page when something
    /// changed.
    @discardableResult
    public func commitLiveStroke(source: DrawingSource) -> Int? {
        guard let liveStroke = liveStrokes[source] else { return nil }
        liveStrokes[source] = nil
        guard !liveStroke.stroke.points.isEmpty else { return nil }
        let page = liveStroke.page
        change(page, .stroke) { $0.strokes.append(liveStroke.stroke) }
        return page
    }

    /// Replaces the strokes of `page` with what this device's input layer reports, e.g.
    /// PencilKit after a stroke ends. Ends this device's stroke in progress on that page; the
    /// other sources keep theirs. Returns whether something changed.
    @discardableResult
    public func replaceStrokes(_ strokes: [DrawingStroke], onPage page: Int) -> Bool {
        if liveStroke?.page == page {
            cancelLiveStroke()
        }
        return change(page, .stroke) { $0.strokes = strokes }
    }

    @discardableResult
    public func addStrokes(_ strokes: [DrawingStroke], drawnOn background: CanvasBackground, onPage page: Int) -> Bool {
        let drawing = drawing(onPage: page)
        guard drawing.background == background, !strokes.isEmpty else { return false }
        // Added to what other devices drew meanwhile.
        return replaceStrokes(drawing.strokes + strokes, onPage: page)
    }

    /// Removes the visible strokes of `page`; the canvas and the strokes of the other
    /// canvas stay (DRAW-04). Strokes in progress go on and are added when they end.
    @discardableResult
    public func clear(page: Int) -> Bool {
        change(page, .clear) { $0.clear() }
    }

    /// Shows the slide or the white canvas on `page`, each with its own strokes (DRAW-04).
    /// Switching drops the strokes in progress on `page`.
    @discardableResult
    public func setBackground(_ background: CanvasBackground, onPage page: Int) -> Bool {
        change(page, .background) { $0.setBackground(background) }
    }

    // MARK: - Undo (DRAW-08)

    // Every query and step names its page: the caller passes the visible slide, so undo can
    // never change another one. The histories of the other pages stay until the draw session
    // ends. All sources share them: undo takes back the latest change, whoever made it. A
    // stroke in progress is no change yet, so undo and redo leave it alone, unless the step
    // switches the canvas. `canUndo` and `canRedo` come from `DrawingControlling`.

    /// The change that `undo(onPage:)` would take back, `nil` when there is none.
    public func undoChange(onPage page: Int) -> DrawingChange? {
        histories[page]?.undoStack.last?.change
    }

    /// The change that `redo(onPage:)` would repeat, `nil` when there is none.
    public func redoChange(onPage page: Int) -> DrawingChange? {
        histories[page]?.redoStack.last?.change
    }

    /// Restores the drawing of `page` before its last change. Returns whether it did.
    @discardableResult
    public func undo(onPage page: Int) -> Bool {
        guard var history = histories[page], let step = history.undoStack.popLast() else { return false }
        history.redoStack.append(PageHistory.Step(drawing: drawing(onPage: page), change: step.change))
        histories[page] = history
        store(step.drawing, onPage: page)
        return true
    }

    /// Repeats the last undone change of `page`. Returns whether it did.
    @discardableResult
    public func redo(onPage page: Int) -> Bool {
        guard var history = histories[page], let step = history.redoStack.popLast() else { return false }
        history.undoStack.append(PageHistory.Step(drawing: drawing(onPage: page), change: step.change))
        histories[page] = history
        store(step.drawing, onPage: page)
        return true
    }

    // MARK: - Stored drawings (DRAW-06, DRAW-07)

    /// Takes over drawings loaded from the companion file. A stored page replaces the page in
    /// memory and loses its undo history; pages that are only in memory stay.
    public func loadStoredPages(_ stored: [Int: PageDrawing]) {
        var merged = pages
        for (page, drawing) in stored where merged[page] != drawing {
            cancelLiveStrokes(onPage: page, switchingTo: drawing.background)
            merged[page] = drawing.isEmpty ? nil : drawing
            histories[page] = nil
        }
        pages = merged
    }

    /// Takes over the drawings of all pages after iCloud sync changed them (SYNC-02): unlike
    /// `loadStoredPages(_:)`, a page missing in `synced` is empty now. A changed page loses its
    /// undo history, which could bring back strokes another device removed; unchanged pages keep
    /// theirs. Strokes in progress go on, unless their page switched its canvas.
    public func applySyncedPages(_ synced: [Int: PageDrawing]) {
        var updated: [Int: PageDrawing] = [:]
        for (page, drawing) in synced where !drawing.isEmpty {
            updated[page] = drawing
        }
        for page in Set(pages.keys).union(updated.keys) where pages[page] != updated[page] {
            cancelLiveStrokes(onPage: page, switchingTo: updated[page]?.background ?? PageDrawing().background)
            histories[page] = nil
        }
        pages = updated
    }

    /// Deletes every drawing and its undo history, when "Save drawings" is turned off
    /// (DRAW-06). Draw mode and the color stay.
    public func deleteAll() {
        pages = [:]
        histories.removeAll()
        cancelLiveStrokes { _, _ in true }
    }

    // MARK: - Reload

    /// A recompiled PDF has `pageCount` pages (DOC-08). Drawings of pages it no longer has
    /// are kept, like the notes (NOTES-10), so a deck that is short for one compile gets
    /// them back; only their undo history and strokes in progress end. Without "Save
    /// drawings" they are removed, since they are not stored (DRAW-06).
    public func pageCountChanged(to pageCount: Int) {
        if !keepsDrawings {
            pages = pages.filter { $0.key < pageCount }
        }
        histories = histories.filter { $0.key < pageCount }
        cancelLiveStrokes { _, stroke in stroke.page >= pageCount }
    }

    // MARK: - Private

    /// The first start and the last stop of a draw session (DRAW-06, DRAW-08).
    private func resetForDrawSession() {
        if !keepsDrawings {
            pages = [:]
        }
        histories.removeAll()
    }

    /// Drops the matching strokes in progress. Writes only when there are some, so nothing
    /// that shows them updates in vain.
    private func cancelLiveStrokes(where matches: (DrawingSource, LiveStroke) -> Bool) {
        let kept = liveStrokes.filter { !matches($0.key, $0.value) }
        if kept.count != liveStrokes.count {
            liveStrokes = kept
        }
    }

    /// Drops the strokes in progress on `page` when it is about to switch to the canvas
    /// `background`, so a stroke never lands on a canvas it was not drawn on (ADR 0024).
    private func cancelLiveStrokes(onPage page: Int, switchingTo background: CanvasBackground) {
        guard background != drawing(onPage: page).background else { return }
        cancelLiveStrokes { _, stroke in stroke.page == page }
    }

    /// Applies `edit` to the drawing of `page` and records the old drawing for undo, unless
    /// nothing changed, so undo never steps through a no-op clear.
    @discardableResult
    private func change(_ page: Int, _ kind: DrawingChange, _ edit: (inout PageDrawing) -> Void) -> Bool {
        let old = drawing(onPage: page)
        var new = old
        edit(&new)
        guard new != old else { return false }
        histories[page, default: PageHistory()].record(old, kind)
        store(new, onPage: page)
        return true
    }

    /// Every edit, undo and redo ends here, so this also covers undoing a canvas switch.
    private func store(_ drawing: PageDrawing, onPage page: Int) {
        cancelLiveStrokes(onPage: page, switchingTo: drawing.background)
        pages[page] = drawing.isEmpty ? nil : drawing
    }
}

/// The host's own controls act on the model directly, as `.local` (ADR 0024).
extension DocumentDrawings: DrawingControlling {}

extension DrawingSource {
    /// Sorts strokes in progress into a stable order with `.local` on top.
    fileprivate var stackingKey: (Int, String) {
        switch self {
        case .remote(let id): (0, id.uuidString)
        case .local: (1, "")
        }
    }
}

/// Undo and redo snapshots of one page.
private struct PageHistory {
    /// The drawing a step brings back and the change it takes back or repeats.
    struct Step {
        var drawing: PageDrawing
        var change: DrawingChange
    }

    var undoStack: [Step] = []
    var redoStack: [Step] = []

    mutating func record(_ old: PageDrawing, _ change: DrawingChange) {
        undoStack.append(Step(drawing: old, change: change))
        redoStack.removeAll()
    }
}
