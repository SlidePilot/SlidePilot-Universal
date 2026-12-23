import Foundation
import SlidePilotCore

/// A command the controller user gives for the selected presentation (REM-05, REM-07).
public enum ControllerCommand: Sendable, Equatable {
    case nextSlide
    case previousSlide
    case setCurtain(RemoteCurtain)
    case pointerMoved(PointerPosition)
    case pointerFinished
    /// Starts or stops the host's time (TIME-02).
    case setTimeRunning(Bool)
    case resetTime
    /// Set Timer (TIME-03); zero turns the timer off.
    case setTimer(seconds: Int)
    /// Turn Off Timer (TIME-04).
    case turnOffTimer
    /// Set Timer with an end time (TIME-10).
    case setEndTime(Date)
    /// Shows this part of the current slide to the audience (PRE-03).
    case setZoom(SlideZoom, animated: Bool)
}

/// What a controller knows about the host it controls and what it sends next (REM-04,
/// REM-05, REM-07). The controller side of `RemoteHostState`: no I/O, the app feeds it the
/// host's messages and the user's actions and sends the returned messages in order.
///
/// Flow (see `RemoteHostState`): after verification the host sends its presentations; the
/// controller selects one with its image size; the host answers with status and images and
/// sends them again on every change.
public struct RemoteControllerState: Sendable, Equatable {
    /// The host's open presentations; empty until the host sent them.
    public private(set) var presentations: [PresentationSummary] = []
    /// Whether the host sent its presentations since the connection was verified.
    public private(set) var hasPresentations = false
    /// The presentation this controller shows and controls.
    public private(set) var selection: PresentationID?
    /// Meta and notes of the selection; `nil` until the host sent them.
    public private(set) var status: PresentationStatus?
    /// The newest images of the selection; `nil` until the host sent them.
    public private(set) var images: SlideImages?
    /// The time of the selection, continued on this device's clock from when it arrived
    /// (TIME-07); `nil` until the host sent it, so a host older than 2.1 shows no time.
    public private(set) var timer: PresentationTimer?
    /// The host's timer warnings (TIME-08), so this device warns at the same moments;
    /// `nil` for a host that sends none, which leaves the device's own settings (#299).
    public private(set) var timerWarnings: TimerWarningThresholds?
    /// Whether the host takes an end time for its timer (TIME-10); `false` for a host older
    /// than 2.3, so Set Timer offers only the duration there.
    public private(set) var acceptsEndTime = false
    /// What the audience sees of the selection's current slide (PRE-03); `nil` until the
    /// host sent it, so a host older than 2.1 offers no zoom.
    public private(set) var zoom: SlideZoom?
    /// The title of the selection the host closed, until the user picks another one.
    public private(set) var closedTitle: String?

    /// The selection to pick again when the host lists it after a reconnect.
    private var preferredSelection: PresentationID?
    /// The user went back to the list of presentations: a reconnect must not open the only
    /// presentation again, until the user picks one.
    private var userChoseList = false
    private var imageSize = PixelSize(width: 1, height: 1)
    /// What the controller tells the host it can do.
    private let features: ControllerFeatures?
    private var drawing = ControllerDrawingState()

    /// With `features.vectorDrawings` the host sends slide images without the drawing, so only
    /// an app that shows `drawing(onPage:)` may set it (ADR 0024).
    public init(features: ControllerFeatures? = nil) {
        self.features = features
    }

    /// The selected presentation's entry in the host's list.
    public var selectedPresentation: PresentationSummary? {
        presentations.first { $0.id == selection }
    }

    /// The connection was verified (again). Everything the host sent before is outdated;
    /// the selection is picked again once the host lists it.
    public mutating func connectionVerified() {
        preferredSelection = selection ?? preferredSelection
        presentations = []
        hasPresentations = false
        selection = nil
        clearSelectionContent()
        // The host counts stroke ids and revisions per connection.
        drawing = ControllerDrawingState()
    }

    /// The connection was lost; the content stays until the host sends it again. Draw mode ends
    /// (REM-08).
    public mutating func connectionLost() {
        drawing.connectionLost()
    }

    /// A message of the host, received at `now`. Returns what to send in answer.
    public mutating func receive(_ message: HostMessage, at now: Date = Date()) -> [ControllerMessage] {
        switch message {
        case .presentations(let list):
            let isFirstList = !hasPresentations
            if let selection, !list.contains(where: { $0.id == selection }) {
                // The host also sends `presentationClosed`; this keeps the state right
                // without it.
                closeSelection()
            }
            presentations = list
            hasPresentations = true
            guard selection == nil, isFirstList else { return [] }
            // Pick the previous presentation again after a reconnect, or the only one.
            if let preferred = preferredSelection, list.contains(where: { $0.id == preferred }) {
                return select(preferred)
            }
            if list.count == 1, closedTitle == nil, !userChoseList {
                return select(list[0].id)
            }
            return []
        case .status(let newStatus):
            guard newStatus.presentationID == selection else { return [] }
            status = newStatus
        case .slideImages(let newImages):
            guard newImages.presentationID == selection else { return [] }
            images = newImages
        case .presentationClosed(let id):
            guard id == selection else { return [] }
            closeSelection()
        case .time(let id, let time):
            guard id == selection else { return [] }
            timer = time.timer(at: now)
            timerWarnings = time.warnings?.thresholds
            acceptsEndTime = time.acceptsEndTime ?? false
        case .zoom(let id, let newZoom):
            guard id == selection else { return [] }
            zoom = newZoom.slideZoom
        case .drawing(let id, let update):
            guard id == selection else { return [] }
            drawing.receive(update, slideCount: status?.slideCount, visiblePages: visiblePages)
        case .liveStrokes(let id, let strokes):
            guard id == selection else { return [] }
            drawing.receive(strokes, slideCount: status?.slideCount)
        case .trustRemoved:
            // The session deletes the key and ends the connection.
            break
        }
        return []
    }

    /// The user picked a presentation of the host.
    public mutating func select(_ id: PresentationID) -> [ControllerMessage] {
        guard presentations.contains(where: { $0.id == id }) else { return [] }
        selection = id
        preferredSelection = id
        userChoseList = false
        closedTitle = nil
        clearSelectionContent()
        return [.selectPresentation(id, imageSize: imageSize, features: features)]
    }

    /// The user went back to the list of presentations. The host keeps sending updates of
    /// the old selection; they are ignored. The list also stays after a reconnect.
    public mutating func deselect() -> [ControllerMessage] {
        var messages: [ControllerMessage] = selection == nil ? [] : [.pointerFinished]
        // The host does not learn that the selection ended, only that the drawing did.
        messages += draw(.stopDrawing)
        selection = nil
        preferredSelection = nil
        userChoseList = true
        clearSelectionContent()
        return messages
    }

    /// The controller's slide area changed. Returns `setImageSize` only when it changed and
    /// a presentation is selected; the selection sends the size itself.
    public mutating func setImageSize(_ size: PixelSize) -> [ControllerMessage] {
        guard size != imageSize else { return [] }
        imageSize = size
        return selection == nil ? [] : [.setImageSize(size)]
    }

    /// The image size to ask for, for a slide area of `width` × `height` pixels: rounded up
    /// to multiples of 128 px, so resizing a window does not make the host render the
    /// images again for every pixel.
    public static func requestedImageSize(width: Double, height: Double) -> PixelSize {
        func rounded(_ value: Double) -> Int {
            guard value.isFinite, value > 0 else { return 128 }
            return Int((min(value, 8192) / 128).rounded(.up)) * 128
        }
        return PixelSize(width: rounded(width), height: rounded(height))
    }

    /// A command for the selected presentation; nothing without a selection. Time and zoom
    /// commands need the host's time or zoom, which a host older than 2.1 does not send.
    public func command(_ command: ControllerCommand) -> [ControllerMessage] {
        guard selection != nil else { return [] }
        switch command {
        case .nextSlide: return [.nextSlide]
        case .previousSlide: return [.previousSlide]
        case .setCurtain(let curtain): return [.setCurtain(curtain)]
        case .pointerMoved(let position): return [.pointerMoved(position)]
        case .pointerFinished: return [.pointerFinished]
        case .setTimeRunning(let running): return timer == nil ? [] : [.setTimeRunning(running)]
        case .resetTime: return timer == nil ? [] : [.resetTime]
        case .setTimer(let seconds): return timer == nil ? [] : [.setTimer(seconds: seconds)]
        case .turnOffTimer: return timer == nil ? [] : [.turnOffTimer]
        case .setEndTime(let endTime):
            return timer == nil || !acceptsEndTime ? [] : [.setEndTime(secondsSince1970: endTime.timeIntervalSince1970)]
        case .setZoom(let newZoom, let animated):
            guard zoom != nil, let status else { return [] }
            return [.setZoom(RemoteZoom(newZoom), slideIndex: status.slideIndex, animated: animated)]
        }
    }

    /// The fraction of the presentation shown so far: the slide number over the slide
    /// count, so the last slide is 1.
    public var progress: Double? {
        guard let status, status.slideCount > 0 else { return nil }
        return Double(min(max(status.slideNumber, 0), status.slideCount)) / Double(status.slideCount)
    }

    // MARK: - Drawing (REM-08, ADR 0024)

    /// Whether Draw is offered: the host sent its drawing, which an older host never does.
    public var canDraw: Bool { drawing.isAvailable }

    /// Whether this controller is in draw mode. Ends with the selection and the connection.
    public var isDrawing: Bool { drawing.isDrawing }

    /// The part of the page the slide images show; the drawing is relative to the whole page.
    public var slideSection: RelativeRect { drawing.section }

    /// The host's drawing of the shown pages, by page index.
    public var drawnPages: [Int: ControllerDrawnPage] { drawing.pages }

    /// The strokes above the drawings, bottom to top: those in progress on the other devices,
    /// then this controller's own until the host settled them.
    public var liveStrokes: [LiveStroke] { drawing.liveStrokes }

    /// The same without the stroke this controller is drawing, for an input layer that shows
    /// it itself.
    public var liveStrokesWithoutOwn: [LiveStroke] { drawing.liveStrokesWithoutOwn }

    /// The host's drawing of a shown page; empty for a page the host did not send.
    public func drawing(onPage page: Int) -> PageDrawing {
        drawing.pages[page]?.drawing ?? PageDrawing()
    }

    /// `liveStrokes` of `page`.
    public func liveStrokes(onPage page: Int) -> [DrawingStroke] {
        liveStrokes.filter { $0.page == page }.map(\.stroke)
    }

    /// The change undo would take back on `page`, whichever device made it.
    public func undoChange(onPage page: Int) -> DrawingChange? {
        drawing.pages[page]?.undo
    }

    /// The change redo would repeat on `page`.
    public func redoChange(onPage page: Int) -> DrawingChange? {
        drawing.pages[page]?.redo
    }

    /// A drawing command of the user. Returns nothing before the host sent its drawing, and
    /// for every command but `startDrawing` outside draw mode.
    public mutating func draw(_ command: RemoteDrawingCommand) -> [ControllerMessage] {
        drawing.perform(command, slideCount: status?.slideCount)
    }

    /// Finished strokes an input layer reports instead of the stroke in progress (PencilKit).
    /// Nothing if `page` no longer shows the canvas `background` they were drawn on (ADR 0024).
    public mutating func addStrokes(
        _ strokes: [DrawingStroke], drawnOn background: CanvasBackground, onPage page: Int
    ) -> [ControllerMessage] {
        drawing.addStrokes(strokes, drawnOn: background, onPage: page, slideCount: status?.slideCount)
    }

    /// The slides of the status and, until the new images arrive, those of the images.
    private var visiblePages: Set<Int> {
        // Wraps instead of trapping, whatever index the host sent.
        Set([status?.slideIndex, images?.slideIndex].compactMap(\.self).flatMap { [$0, $0 &+ 1] })
    }

    private mutating func closeSelection() {
        closedTitle = selectedPresentation?.title ?? closedTitle
        selection = nil
        preferredSelection = nil
        clearSelectionContent()
    }

    /// Forgets what the host sent about the selection.
    private mutating func clearSelectionContent() {
        status = nil
        images = nil
        timer = nil
        timerWarnings = nil
        acceptsEndTime = false
        zoom = nil
        drawing.endSelection()
    }
}
