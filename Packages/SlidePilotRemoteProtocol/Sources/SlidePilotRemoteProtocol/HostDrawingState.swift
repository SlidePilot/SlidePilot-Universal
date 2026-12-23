import SlidePilotCore

/// The drawing part of `RemoteHostState` for one controller (REM-08, ADR 0024): checks its
/// drawing commands, and decides which pages, strokes in progress and settled strokes it is
/// sent. No I/O, and the time comes from outside.
///
/// A stroke is settled once the app reported presentations that include its effect, so the
/// controller never drops its own echo before it has the host's stroke.
struct HostDrawingState: Sendable {
    /// At most about 30 messages with strokes in progress a second.
    static let liveStrokeInterval = Duration.milliseconds(33)

    /// The commands to perform, and an update to send at once.
    struct Answer: Sendable, Equatable {
        var commands: [RemoteDrawingCommand] = []
        var update: RemoteDrawingUpdate?
    }

    /// The controller's stroke that has begun and not ended.
    private struct OpenStroke: Sendable {
        let id: UInt32
        /// The app reported it. If it is gone afterwards, the host dropped it, for example
        /// because the page switched its canvas.
        var wasReported = false
    }

    /// What the controller shows of one page. Without the strokes of the hidden canvas.
    private struct ShownPage: Sendable, Equatable {
        let page: Int
        let drawing: PageDrawing
        let history: HostedDrawingHistory

        init(page: Int, drawing: PageDrawing?, history: HostedDrawingHistory) {
            self.page = page
            self.drawing = PageDrawing(strokes: drawing?.strokes ?? [], background: drawing?.background ?? .transparent)
            self.history = history
        }
    }

    // For as long as the controller is connected.

    /// The source the app draws with for this controller; `nil` if the app does not offer
    /// drawing.
    private let source: DrawingSource?
    private var revision = 0
    /// The highest stroke id that ended, was cancelled or was dropped.
    private var closedStrokeID: UInt32?
    /// The highest of these whose effect the app reported.
    private var settledStrokeID: UInt32?

    // For the selected presentation.

    /// Whether the controller gets the drawing as vectors and slide images without it.
    private(set) var sendsVectors = false
    private var isDrawing = false
    private var openStroke: OpenStroke?
    private var sentPages: [ShownPage]?
    private var sentSection = RelativeRect.fullPage
    private var sentSettledStrokeID: UInt32?
    /// `nil` until the first message: the list is always sent once, also when it is empty,
    /// because an older one may still be on its way to the controller.
    private var sentLiveStrokes: [LiveStroke]?
    private var lastLiveStrokeSend: ContinuousClock.Instant?
    /// When strokes in progress held back by the rate limit are due; `nil` if none are.
    private(set) var liveStrokesDue: ContinuousClock.Instant?

    init(source: DrawingSource?) {
        self.source = source
    }

    /// The controller selected a presentation.
    mutating func select(features: ControllerFeatures?) {
        sendsVectors = source != nil && features?.vectorDrawings == true
    }

    /// The controller's selection ended. Returns whether it was drawing, so its source must
    /// stop.
    mutating func endSelection() -> Bool {
        let wasDrawing = isDrawing
        var next = HostDrawingState(source: source)
        next.revision = revision
        next.closedStrokeID = max(closedStrokeID, openStroke?.id)
        // The controller forgot its strokes along with the selection.
        next.settledStrokeID = next.closedStrokeID
        self = next
        return wasDrawing
    }

    // MARK: - Commands

    /// Checks a drawing message for a presentation with `slideCount` slides. Whatever is not
    /// allowed or malformed is dropped; a dropped stroke is still settled.
    mutating func receive(_ message: ControllerMessage, slideCount: Int) -> Answer {
        guard sendsVectors else { return Answer() }
        func isPage(_ page: Int) -> Bool { page >= 0 && page < slideCount }
        switch message {
        case .setDrawing(let starts):
            guard starts != isDrawing else { return Answer() }
            isDrawing = starts
            if !starts { closeOpenStroke() }
            return Answer(commands: [starts ? .startDrawing : .stopDrawing])
        case .beginStroke(let start):
            guard isNew(start.id) else { return Answer() }
            guard isDrawing, isPage(start.page), let color = start.color.strokeColor, let points = start.points.relativePoints else {
                return drop(start.id)
            }
            // The drawing model drops a stroke that has not ended.
            closeOpenStroke()
            openStroke = OpenStroke(id: start.id)
            return Answer(commands: [.beginStroke(page: start.page, points: points, ink: DrawingInk(storedColor: color))])
        case .extendStroke(let id, let points):
            guard openStroke?.id == id else { return drop(id) }
            guard let points = points.relativePoints, !points.isEmpty else { return Answer() }
            return Answer(commands: [.extendStroke(points: points)])
        case .endStroke(let id, let points):
            guard openStroke?.id == id else { return drop(id) }
            closeOpenStroke()
            // Without its end the stroke is not what was drawn.
            guard let points = points.relativePoints else { return Answer(commands: [.cancelStroke]) }
            return Answer(commands: [.endStroke(points: points)])
        case .cancelStroke(let id):
            guard openStroke?.id == id else { return drop(id) }
            closeOpenStroke()
            return Answer(commands: [.cancelStroke])
        case .clearDrawing(let page):
            return isDrawing && isPage(page) ? Answer(commands: [.clear(page: page)]) : Answer()
        case .setCanvas(let canvas, let page):
            return isDrawing && isPage(page) ? Answer(commands: [.setBackground(canvas.background, page: page)]) : Answer()
        case .undoDrawing(let page):
            return isDrawing && isPage(page) ? Answer(commands: [.undo(page: page)]) : Answer()
        case .redoDrawing(let page):
            return isDrawing && isPage(page) ? Answer(commands: [.redo(page: page)]) : Answer()
        case .selectPresentation, .setImageSize, .nextSlide, .previousSlide, .setCurtain, .pointerMoved, .pointerFinished,
             .setTimeRunning, .resetTime, .setTimer, .turnOffTimer, .setEndTime, .setZoom:
            return Answer()
        }
    }

    /// Ids increase, so an id that is not new belongs to a stroke that began or is closed.
    private func isNew(_ id: UInt32) -> Bool {
        guard let known = max(closedStrokeID, openStroke?.id) else { return true }
        return id > known
    }

    private mutating func closeOpenStroke() {
        guard let openStroke else { return }
        closedStrokeID = openStroke.id
        self.openStroke = nil
    }

    /// Ignores a stroke but settles it. Settling covers the ids below too, so a stroke still
    /// in progress is cancelled, and strokes whose effect the app has not reported yet are
    /// waited for.
    private mutating func drop(_ id: UInt32) -> Answer {
        guard isNew(id) else { return Answer() }
        let commands: [RemoteDrawingCommand] = openStroke == nil ? [] : [.cancelStroke]
        let isWaiting = openStroke != nil || closedStrokeID != settledStrokeID
        openStroke = nil
        closedStrokeID = id
        guard !isWaiting else { return Answer(commands: commands) }
        settledStrokeID = id
        return Answer(update: makeUpdate(pages: []))
    }

    // MARK: - Updates

    /// The app reported presentations that include every command performed so far.
    mutating func settle(with presentation: HostedPresentation) {
        guard let source else { return }
        if presentation.liveStrokes[source] != nil {
            openStroke?.wasReported = true
        } else if openStroke?.wasReported == true {
            closeOpenStroke()
        }
        settledStrokeID = closedStrokeID
    }

    /// What changed for the controller since the last time.
    mutating func messages(for presentation: HostedPresentation, at now: ContinuousClock.Instant) -> [HostMessage] {
        guard sendsVectors else { return [] }
        var messages: [HostMessage] = []
        let shown = Self.shownPages(of: presentation)
        // All pages when the slide changed, otherwise only those with a change.
        let changed = shown.map(\.page) == sentPages?.map(\.page) ? shown.filter { sentPages?.contains($0) == false } : shown
        if !changed.isEmpty || presentation.slideSection != sentSection || settledStrokeID != sentSettledStrokeID {
            sentPages = shown
            sentSection = presentation.slideSection
            messages.append(.drawing(presentation.id, makeUpdate(pages: changed.map {
                RemotePageDrawing(page: $0.page, drawing: $0.drawing, undo: $0.history.undo, redo: $0.history.redo)
            })))
        }
        // A finished stroke moves from the strokes in progress to its page; both go out
        // together, so it is not shown twice.
        return messages + liveStrokeMessages(for: presentation, at: now, isDue: !changed.isEmpty)
    }

    /// The strokes in progress of the other devices, if they changed and the rate limit
    /// allows it (or `isDue`); otherwise `liveStrokesDue` says when to ask again.
    mutating func liveStrokeMessages(
        for presentation: HostedPresentation, at now: ContinuousClock.Instant, isDue: Bool = false
    ) -> [HostMessage] {
        guard sendsVectors else { return [] }
        liveStrokesDue = nil
        let pages = Self.shownPages(of: presentation).map(\.page)
        let strokes = presentation.liveStrokes
            .filter { $0.key != source && pages.contains($0.value.page) }
            .sorted { Self.stackingKey($0.key) < Self.stackingKey($1.key) }
            .map(\.value)
        guard strokes != sentLiveStrokes else { return [] }
        if !isDue, let lastLiveStrokeSend, now < lastLiveStrokeSend + Self.liveStrokeInterval {
            liveStrokesDue = lastLiveStrokeSend + Self.liveStrokeInterval
            return []
        }
        // The empty list of a new selection does not hold back the first stroke.
        if sentLiveStrokes != nil || !strokes.isEmpty { lastLiveStrokeSend = now }
        sentLiveStrokes = strokes
        return [.liveStrokes(presentation.id, strokes.map(RemoteLiveStroke.init))]
    }

    private mutating func makeUpdate(pages: [RemotePageDrawing]) -> RemoteDrawingUpdate {
        revision += 1
        sentSettledStrokeID = settledStrokeID
        return RemoteDrawingUpdate(
            revision: revision, pages: pages, settledStrokeID: settledStrokeID, section: RemoteSection(sentSection)
        )
    }

    /// The current and the next slide.
    private static func shownPages(of presentation: HostedPresentation) -> [ShownPage] {
        let current = ShownPage(
            page: presentation.slideIndex, drawing: presentation.currentDrawing, history: presentation.currentDrawingHistory
        )
        guard presentation.slideIndex + 1 < presentation.slideCount else { return [current] }
        return [current, ShownPage(
            page: presentation.slideIndex + 1, drawing: presentation.nextDrawing, history: presentation.nextDrawingHistory
        )]
    }

    /// The host's order: controllers in a fixed order, the host's own stroke on top.
    private static func stackingKey(_ source: DrawingSource) -> (Int, String) {
        switch source {
        case .remote(let id): (0, id.uuidString)
        case .local: (1, "")
        }
    }

    private func max(_ first: UInt32?, _ second: UInt32?) -> UInt32? {
        [first, second].compactMap(\.self).max()
    }
}
