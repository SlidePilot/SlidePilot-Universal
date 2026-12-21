import SlidePilotCore

/// The drawing part of `RemoteControllerState` (REM-08, ADR 0024): the host's drawing, the
/// strokes in progress of the other devices and this controller's own strokes until the host
/// settled them.
struct ControllerDrawingState: Sendable, Equatable {
    struct Page: Sendable, Equatable {
        var drawing: PageDrawing
        var undo: DrawingChange?
        var redo: DrawingChange?
    }

    /// A stroke of this controller that is shown at once, before the host has it.
    private struct PendingStroke: Sendable, Equatable {
        let id: UInt32
        var liveStroke: LiveStroke
        var isInProgress = true
    }

    /// `nil` until the host sent its drawing of the selection, which an older host never does.
    private var revision: Int?
    private(set) var isDrawing = false
    private(set) var pages: [Int: Page] = [:]
    private(set) var section = RelativeRect.fullPage
    private var otherStrokes: [LiveStroke] = []
    /// Oldest first; only the last one can be in progress.
    private var pendingStrokes: [PendingStroke] = []
    /// Ids increase for as long as the controller is connected.
    private var nextStrokeID: UInt32 = 1

    var isAvailable: Bool { revision != nil }

    /// The other devices' strokes in progress on `page`, then this controller's own strokes
    /// in order.
    func liveStrokes(onPage page: Int) -> [DrawingStroke] {
        (otherStrokes + pendingStrokes.map(\.liveStroke)).filter { $0.page == page }.map(\.stroke)
    }

    /// Another selection, or none: everything but the stroke ids starts over.
    mutating func endSelection() {
        var next = ControllerDrawingState()
        next.nextStrokeID = nextStrokeID
        self = next
    }

    // MARK: - Host messages

    /// Takes over an update unless it is older than the last one or malformed. `slideCount` is
    /// `nil` while unknown. Of the pages sent before, only `visiblePages` are kept.
    mutating func receive(_ update: RemoteDrawingUpdate, slideCount: Int?, visiblePages: Set<Int>) {
        if let revision, update.revision <= revision { return }
        var received: [Int: Page] = [:]
        for page in update.pages {
            guard Self.isPage(page.page, slideCount: slideCount), let drawing = page.pageDrawing else { return }
            received[page.page] = Page(drawing: drawing, undo: page.undo?.drawingChange, redo: page.redo?.drawingChange)
        }
        var newSection = RelativeRect.fullPage
        if let section = update.section {
            guard let rect = section.relativeRect else { return }
            newSection = rect
        }
        revision = update.revision
        section = newSection
        pages = pages.filter { visiblePages.contains($0.key) }.merging(received) { $1 }
        if let settled = update.settledStrokeID {
            pendingStrokes.removeAll { $0.id <= settled }
        }
    }

    /// Takes over the strokes in progress of the other devices, unless one is malformed.
    mutating func receive(_ strokes: [RemoteLiveStroke], slideCount: Int?) {
        let valid = strokes.filter { Self.isPage($0.page, slideCount: slideCount) }.compactMap(\.liveStroke)
        guard isAvailable, valid.count == strokes.count else { return }
        otherStrokes = valid
    }

    // MARK: - Commands

    /// Applies `command` to this controller's own state and returns the messages for the host.
    /// Nothing before the host sent its drawing, outside draw mode or for a page the
    /// presentation does not have.
    mutating func perform(_ command: RemoteDrawingCommand, slideCount: Int?) -> [ControllerMessage] {
        guard isAvailable else { return [] }
        if command == .startDrawing {
            guard !isDrawing else { return [] }
            isDrawing = true
            return [.setDrawing(true)]
        }
        guard isDrawing else { return [] }
        switch command {
        case .startDrawing:
            return []
        case .stopDrawing:
            isDrawing = false
            removeStrokeInProgress()
            return [.setDrawing(false)]
        case .beginStroke(let page, let points, let color):
            guard Self.isPage(page, slideCount: slideCount) else { return [] }
            // The host drops a stroke that has not ended, too.
            removeStrokeInProgress()
            let id = nextStrokeID
            nextStrokeID += 1
            let stroke = DrawingStroke(color: color, points: points)
            pendingStrokes.append(PendingStroke(id: id, liveStroke: LiveStroke(page: page, stroke: stroke)))
            return [.beginStroke(RemoteStrokeStart(id: id, page: page, color: color, points: points))]
        case .extendStroke(let points):
            guard !points.isEmpty, let id = extendStrokeInProgress(with: points) else { return [] }
            return [.extendStroke(id: id, points: RemotePoints(points))]
        case .endStroke(let points):
            guard let id = extendStrokeInProgress(with: points) else { return [] }
            pendingStrokes[pendingStrokes.count - 1].isInProgress = false
            return [.endStroke(id: id, points: RemotePoints(points))]
        case .cancelStroke:
            guard let id = removeStrokeInProgress() else { return [] }
            return [.cancelStroke(id: id)]
        case .clear(let page):
            return Self.isPage(page, slideCount: slideCount) ? [.clearDrawing(page: page)] : []
        case .setBackground(let background, let page):
            return Self.isPage(page, slideCount: slideCount) ? [.setCanvas(RemoteCanvas(background), page: page)] : []
        case .undo(let page):
            return Self.isPage(page, slideCount: slideCount) ? [.undoDrawing(page: page)] : []
        case .redo(let page):
            return Self.isPage(page, slideCount: slideCount) ? [.redoDrawing(page: page)] : []
        }
    }

    /// Returns the id of the stroke; `nil` if there is none, for example because the host
    /// dropped it.
    private mutating func extendStrokeInProgress(with points: [RelativePoint]) -> UInt32? {
        guard let last = pendingStrokes.last, last.isInProgress else { return nil }
        pendingStrokes[pendingStrokes.count - 1].liveStroke.stroke.points += points
        return last.id
    }

    @discardableResult
    private mutating func removeStrokeInProgress() -> UInt32? {
        guard let last = pendingStrokes.last, last.isInProgress else { return nil }
        pendingStrokes.removeLast()
        return last.id
    }

    private static func isPage(_ page: Int, slideCount: Int?) -> Bool {
        page >= 0 && page < slideCount ?? .max
    }
}
