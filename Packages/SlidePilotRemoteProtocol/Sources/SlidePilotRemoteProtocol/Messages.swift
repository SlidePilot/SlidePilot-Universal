import Foundation
import SlidePilotCore

/// Identifies one open presentation (document) of a host. A host with several open
/// documents offers each of them (DOC-01, ADR 0015).
public struct PresentationID: Hashable, Codable, Sendable {
    public let rawValue: UUID

    public init(rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(UUID.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// One entry of the host's list of open presentations.
public struct PresentationSummary: Codable, Sendable, Hashable {
    public let id: PresentationID
    /// The document's display name.
    public let title: String
    public let slideCount: Int

    public init(id: PresentationID, title: String, slideCount: Int) {
        self.id = id
        self.title = title
        self.slideCount = slideCount
    }
}

/// What the presentation display shows instead of the slide. `frozen` (CUR-05, 2.1) keeps
/// the slide shown when the freeze began; older peers read it as `none` in a status and
/// skip it as a command, like any value they do not know (ADR 0017).
public enum RemoteCurtain: String, Codable, Sendable {
    case none, black, white, frozen

    /// A curtain added by a newer peer throws `UnknownWireValue` (ADR 0017).
    public init(from decoder: any Decoder) throws {
        self = try UnknownWireValue.decode(Self.self, from: decoder)
    }
}

/// Meta and notes of the selected presentation (REM-04).
public struct PresentationStatus: Codable, Sendable, Equatable {
    public let presentationID: PresentationID
    /// Zero-based index of the current slide.
    public let slideIndex: Int
    public let slideCount: Int
    public let curtain: RemoteCurtain
    /// Text notes of the current slide as RTF, so formatting survives (NOTES-04); `nil` if
    /// the document has no text notes.
    public let notesRTF: Data?
    /// The slide number the audience sees (NAV-10); `nil` from a host that counts pages or
    /// does not know the field.
    public let counter: RemoteSlideCounter?

    public init(
        presentationID: PresentationID, slideIndex: Int, slideCount: Int, curtain: RemoteCurtain, notesRTF: Data?,
        counter: RemoteSlideCounter? = nil
    ) {
        self.presentationID = presentationID
        self.slideIndex = slideIndex
        self.slideCount = slideCount
        self.curtain = curtain
        self.notesRTF = notesRTF
        self.counter = counter
    }

    /// A curtain this version does not know reads as `.none`, so slide changes and notes
    /// still arrive from a newer host (ADR 0017).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        presentationID = try container.decode(PresentationID.self, forKey: .presentationID)
        slideIndex = try container.decode(Int.self, forKey: .slideIndex)
        slideCount = try container.decode(Int.self, forKey: .slideCount)
        do {
            curtain = try container.decode(RemoteCurtain.self, forKey: .curtain)
        } catch is UnknownWireValue {
            curtain = .none
        }
        notesRTF = try container.decodeIfPresent(Data.self, forKey: .notesRTF)
        counter = try container.decodeIfPresent(RemoteSlideCounter.self, forKey: .counter)
    }

    private enum CodingKeys: String, CodingKey {
        case presentationID, slideIndex, slideCount, curtain, notesRTF, counter
    }

    /// One-based number of the current page.
    public var slideNumber: Int { slideIndex + 1 }

    /// The slide number as shown to the user, the same one the host shows (NAV-10).
    public var displayedCounter: SlideCounter {
        counter?.slideCounter ?? SlideCounter(number: slideNumber, count: slideCount)
    }
}

/// The host's slide counter on the wire (NAV-10).
public struct RemoteSlideCounter: Codable, Sendable, Equatable {
    public let number: Int
    public let count: Int
    /// The build step and how many the slide has; both `nil` for a slide with a single page.
    public let step: Int?
    public let stepCount: Int?

    public init(_ counter: SlideCounter) {
        number = counter.number
        count = counter.count
        step = counter.step?.index
        stepCount = counter.step?.count
    }

    var slideCounter: SlideCounter {
        var slideStep: SlideStep?
        if let step, let stepCount { slideStep = SlideStep(index: step, count: stepCount) }
        return SlideCounter(number: number, count: count, step: slideStep)
    }
}

public enum ImageFormat: String, Codable, Sendable {
    case jpeg, heic

    /// A format added by a newer peer throws `UnknownWireValue`; the slide images that
    /// use it are skipped (ADR 0017).
    public init(from decoder: any Decoder) throws {
        self = try UnknownWireValue.decode(Self.self, from: decoder)
    }
}

/// A compressed slide image. The host sends at least the requested size (PRE-02); the
/// controller scales it down itself.
public struct EncodedImage: Codable, Sendable, Equatable {
    public let format: ImageFormat
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let data: Data

    public init(format: ImageFormat, pixelWidth: Int, pixelHeight: Int, data: Data) {
        self.format = format
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.data = data
    }
}

/// The images of one slide, sent together so the controller never mixes slides (REM-04).
public struct SlideImages: Codable, Sendable, Equatable {
    public let presentationID: PresentationID
    public let slideIndex: Int
    /// The slide as the audience sees it.
    public let current: EncodedImage
    /// The following slide; `nil` on the last slide, where the controller shows black.
    public let next: EncodedImage?
    /// The notes half of the page in split notes mode; `nil` otherwise.
    public let notes: EncodedImage?

    public init(presentationID: PresentationID, slideIndex: Int, current: EncodedImage, next: EncodedImage?, notes: EncodedImage?) {
        self.presentationID = presentationID
        self.slideIndex = slideIndex
        self.current = current
        self.next = next
        self.notes = notes
    }
}

/// Size in pixels the controller wants slide images in.
public struct PixelSize: Codable, Sendable, Equatable {
    public let width: Int
    public let height: Int

    /// Clamped to at least 1×1 pixel.
    public init(width: Int, height: Int) {
        self.width = max(width, 1)
        self.height = max(height, 1)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(width: try container.decode(Int.self, forKey: .width),
                  height: try container.decode(Int.self, forKey: .height))
    }

    private enum CodingKeys: String, CodingKey { case width, height }
}

/// Pointer position relative to the slide: 0…1 on both axes, origin top left.
public struct PointerPosition: Codable, Sendable, Equatable {
    public let x: Double
    public let y: Double

    /// Clamped to the slide; a non-finite value becomes 0.
    public init(x: Double, y: Double) {
        self.x = Self.clamp(x)
        self.y = Self.clamp(y)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(x: try container.decode(Double.self, forKey: .x),
                  y: try container.decode(Double.self, forKey: .y))
    }

    private enum CodingKeys: String, CodingKey { case x, y }

    private static func clamp(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }
}

// MARK: - Host → controller

/// Messages a host sends to a verified controller (REM-04).
public enum HostMessage: RemoteWireMessage, Equatable {
    /// All open presentations. Sent after verification and whenever the list changes.
    case presentations([PresentationSummary])
    /// Meta and notes of the selected presentation. Sent on selection, page change,
    /// curtain change, notes edit and reload.
    case status(PresentationStatus)
    /// Images of the current slide. Sent on selection, page change, notes position change
    /// and reload.
    case slideImages(SlideImages)
    /// The selected presentation was closed on the host.
    case presentationClosed(PresentationID)
    /// The stopwatch or timer of the selected presentation. Sent on selection and on every
    /// change (start, stop, reset, set or turn off the timer), not every second. Older
    /// controllers skip it (ADR 0017).
    case time(PresentationID, RemoteTime)
    /// What the audience sees of the selected presentation's current slide (PRE-03). Sent
    /// on selection and on change, at most about 20 times a second during a pinch; the last
    /// value always arrives. Older controllers skip it (ADR 0017).
    case zoom(PresentationID, RemoteZoom)
    /// The committed drawing of the current and the next slide (REM-08), only to controllers
    /// with `ControllerFeatures.vectorDrawings`. Sent on selection and on every change; the
    /// first one tells the controller that it may draw (ADR 0024).
    case drawing(PresentationID, RemoteDrawingUpdate)
    /// The strokes in progress of the other devices on those slides, all of them in full, to
    /// the same controllers. At most about 30 times a second; the last state always arrives.
    case liveStrokes(PresentationID, [RemoteLiveStroke])
    /// The host user removed this controller from the trusted devices (REM-03); the host
    /// closes the connection next. The controller deletes its key and stops reconnecting.
    /// Only a verified host can send it, so a stranger cannot remove trust (REM-06).
    case trustRemoved

    public static let sender = RemoteRole.host

    private enum Kind: String {
        case presentations, status, slideImages, presentationClosed, trustRemoved, time, zoom, drawing, liveStrokes
    }

    private struct TimeUpdate: Codable {
        let presentationID: PresentationID
        let time: RemoteTime
    }

    private struct ZoomUpdate: Codable {
        let presentationID: PresentationID
        let zoom: RemoteZoom
    }

    private struct DrawingUpdate: Codable {
        let presentationID: PresentationID
        let drawing: RemoteDrawingUpdate
    }

    private struct LiveStrokesUpdate: Codable {
        let presentationID: PresentationID
        let strokes: [RemoteLiveStroke]
    }

    public func wireData() throws(RemoteProtocolError) -> Data {
        switch self {
        case .presentations(let list): try Wire.encode(type: Kind.presentations.rawValue, payload: list)
        case .status(let status): try Wire.encode(type: Kind.status.rawValue, payload: status)
        case .slideImages(let images): try Wire.encode(type: Kind.slideImages.rawValue, payload: images)
        case .presentationClosed(let id): try Wire.encode(type: Kind.presentationClosed.rawValue, payload: id)
        case .trustRemoved: try Wire.encode(type: Kind.trustRemoved.rawValue)
        case .time(let id, let time): try Wire.encode(type: Kind.time.rawValue, payload: TimeUpdate(presentationID: id, time: time))
        case .zoom(let id, let zoom): try Wire.encode(type: Kind.zoom.rawValue, payload: ZoomUpdate(presentationID: id, zoom: zoom))
        case .drawing(let id, let drawing):
            try Wire.encode(type: Kind.drawing.rawValue, payload: DrawingUpdate(presentationID: id, drawing: drawing))
        case .liveStrokes(let id, let strokes):
            try Wire.encode(type: Kind.liveStrokes.rawValue, payload: LiveStrokesUpdate(presentationID: id, strokes: strokes))
        }
    }

    public static func fromWire(_ data: Data) throws(RemoteProtocolError) -> HostMessage? {
        guard let kind = Kind(rawValue: try Wire.type(of: data)) else { return nil }
        return switch kind {
        case .presentations: try Wire.skippablePayload([PresentationSummary].self, from: data).map(HostMessage.presentations)
        case .status: try Wire.skippablePayload(PresentationStatus.self, from: data).map(HostMessage.status)
        case .slideImages: try Wire.skippablePayload(SlideImages.self, from: data).map(HostMessage.slideImages)
        case .presentationClosed: try Wire.skippablePayload(PresentationID.self, from: data).map(HostMessage.presentationClosed)
        case .trustRemoved: .trustRemoved
        case .time: try Wire.skippablePayload(TimeUpdate.self, from: data).map { .time($0.presentationID, $0.time) }
        case .zoom: try Wire.skippablePayload(ZoomUpdate.self, from: data).map { .zoom($0.presentationID, $0.zoom) }
        case .drawing: try Wire.skippablePayload(DrawingUpdate.self, from: data).map { .drawing($0.presentationID, $0.drawing) }
        case .liveStrokes: try Wire.skippablePayload(LiveStrokesUpdate.self, from: data).map { .liveStrokes($0.presentationID, $0.strokes) }
        }
    }
}

// MARK: - Controller → host

/// Messages a verified controller sends to the host (REM-05).
public enum ControllerMessage: RemoteWireMessage, Equatable {
    /// Picks one of the offered presentations; the host answers with status and images.
    /// `features` is new in 2.3; older hosts ignore it.
    case selectPresentation(PresentationID, imageSize: PixelSize, features: ControllerFeatures? = nil)
    /// The controller's slide area changed size.
    case setImageSize(PixelSize)
    case nextSlide
    case previousSlide
    case setCurtain(RemoteCurtain)
    case pointerMoved(PointerPosition)
    case pointerFinished
    /// Starts or stops the time (TIME-02). Not a toggle, so a repeated message does not undo
    /// itself. The messages below are new in 2.1; an older host skips them (ADR 0017).
    case setTimeRunning(Bool)
    /// Back to zero, or to the set time of the timer (TIME-02, TIME-03).
    case resetTime
    /// Set Timer (TIME-03): whole seconds; zero turns the timer off.
    case setTimer(seconds: Int)
    /// Turn Off Timer (TIME-04).
    case turnOffTimer
    /// Set Timer with an end time (TIME-10): the point in time as seconds since 1970. New in
    /// 2.3 and only sent to a host whose time says `acceptsEndTime`; an older host skips it.
    case setEndTime(secondsSince1970: Double)
    /// Shows this part of the current slide to the audience (PRE-03); `animated` like the
    /// host's own zoom commands, off while a pinch follows the fingers. `slideIndex` is the
    /// slide the controller zoomed; the host ignores the zoom once it shows another slide,
    /// so a zoom still on its way never zooms the next one.
    case setZoom(RemoteZoom, slideIndex: Int, animated: Bool)
    /// This controller started or stopped drawing (REM-08). The drawing messages are new in
    /// 2.3 and only go to a host that sent its drawing. Each names its page or its stroke, so
    /// a stroke still ends on its page after a slide change (ADR 0024).
    case setDrawing(Bool)
    case beginStroke(RemoteStrokeStart)
    case extendStroke(id: UInt32, points: RemotePoints)
    /// `points` are the last ones.
    case endStroke(id: UInt32, points: RemotePoints)
    case cancelStroke(id: UInt32)
    case clearDrawing(page: Int)
    case setCanvas(RemoteCanvas, page: Int)
    case undoDrawing(page: Int)
    case redoDrawing(page: Int)

    public static let sender = RemoteRole.controller

    private enum Kind: String {
        case selectPresentation, setImageSize, nextSlide, previousSlide, setCurtain, pointerMoved, pointerFinished
        case setTimeRunning, resetTime, setTimer, turnOffTimer, setEndTime, setZoom
        case setDrawing, beginStroke, extendStroke, endStroke, cancelStroke
        case clearDrawing, setCanvas, undoDrawing, redoDrawing
    }

    private struct ZoomCommand: Codable {
        let zoom: RemoteZoom
        let slideIndex: Int
        let animated: Bool
    }

    private struct Selection: Codable {
        let presentationID: PresentationID
        let imageSize: PixelSize
        let features: ControllerFeatures?
    }

    private struct StrokePoints: Codable {
        let id: UInt32
        let points: RemotePoints
    }

    private struct StrokeReference: Codable {
        let id: UInt32
    }

    private struct PageReference: Codable {
        let page: Int
    }

    private struct CanvasCommand: Codable {
        let canvas: RemoteCanvas
        let page: Int
    }

    public func wireData() throws(RemoteProtocolError) -> Data {
        switch self {
        case .selectPresentation(let id, let size, let features):
            try Wire.encode(
                type: Kind.selectPresentation.rawValue,
                payload: Selection(presentationID: id, imageSize: size, features: features)
            )
        case .setImageSize(let size): try Wire.encode(type: Kind.setImageSize.rawValue, payload: size)
        case .nextSlide: try Wire.encode(type: Kind.nextSlide.rawValue)
        case .previousSlide: try Wire.encode(type: Kind.previousSlide.rawValue)
        case .setCurtain(let curtain): try Wire.encode(type: Kind.setCurtain.rawValue, payload: curtain)
        case .pointerMoved(let position): try Wire.encode(type: Kind.pointerMoved.rawValue, payload: position)
        case .pointerFinished: try Wire.encode(type: Kind.pointerFinished.rawValue)
        case .setTimeRunning(let running): try Wire.encode(type: Kind.setTimeRunning.rawValue, payload: running)
        case .resetTime: try Wire.encode(type: Kind.resetTime.rawValue)
        case .setTimer(let seconds): try Wire.encode(type: Kind.setTimer.rawValue, payload: seconds)
        case .turnOffTimer: try Wire.encode(type: Kind.turnOffTimer.rawValue)
        case .setEndTime(let seconds): try Wire.encode(type: Kind.setEndTime.rawValue, payload: seconds)
        case .setZoom(let zoom, let slideIndex, let animated):
            try Wire.encode(type: Kind.setZoom.rawValue, payload: ZoomCommand(zoom: zoom, slideIndex: slideIndex, animated: animated))
        case .setDrawing(let isDrawing): try Wire.encode(type: Kind.setDrawing.rawValue, payload: isDrawing)
        case .beginStroke(let start): try Wire.encode(type: Kind.beginStroke.rawValue, payload: start)
        case .extendStroke(let id, let points):
            try Wire.encode(type: Kind.extendStroke.rawValue, payload: StrokePoints(id: id, points: points))
        case .endStroke(let id, let points):
            try Wire.encode(type: Kind.endStroke.rawValue, payload: StrokePoints(id: id, points: points))
        case .cancelStroke(let id): try Wire.encode(type: Kind.cancelStroke.rawValue, payload: StrokeReference(id: id))
        case .clearDrawing(let page): try Wire.encode(type: Kind.clearDrawing.rawValue, payload: PageReference(page: page))
        case .setCanvas(let canvas, let page):
            try Wire.encode(type: Kind.setCanvas.rawValue, payload: CanvasCommand(canvas: canvas, page: page))
        case .undoDrawing(let page): try Wire.encode(type: Kind.undoDrawing.rawValue, payload: PageReference(page: page))
        case .redoDrawing(let page): try Wire.encode(type: Kind.redoDrawing.rawValue, payload: PageReference(page: page))
        }
    }

    public static func fromWire(_ data: Data) throws(RemoteProtocolError) -> ControllerMessage? {
        guard let kind = Kind(rawValue: try Wire.type(of: data)) else { return nil }
        switch kind {
        case .selectPresentation:
            return try Wire.skippablePayload(Selection.self, from: data)
                .map { .selectPresentation($0.presentationID, imageSize: $0.imageSize, features: $0.features) }
        case .setImageSize: return try Wire.skippablePayload(PixelSize.self, from: data).map(ControllerMessage.setImageSize)
        case .nextSlide: return .nextSlide
        case .previousSlide: return .previousSlide
        case .setCurtain: return try Wire.skippablePayload(RemoteCurtain.self, from: data).map(ControllerMessage.setCurtain)
        case .pointerMoved: return try Wire.skippablePayload(PointerPosition.self, from: data).map(ControllerMessage.pointerMoved)
        case .pointerFinished: return .pointerFinished
        case .setTimeRunning: return try Wire.skippablePayload(Bool.self, from: data).map(ControllerMessage.setTimeRunning)
        case .resetTime: return .resetTime
        case .setTimer: return try Wire.skippablePayload(Int.self, from: data).map { .setTimer(seconds: $0) }
        case .turnOffTimer: return .turnOffTimer
        case .setEndTime: return try Wire.skippablePayload(Double.self, from: data).map { .setEndTime(secondsSince1970: $0) }
        case .setZoom: return try Wire.skippablePayload(ZoomCommand.self, from: data).map { .setZoom($0.zoom, slideIndex: $0.slideIndex, animated: $0.animated) }
        case .setDrawing: return try Wire.skippablePayload(Bool.self, from: data).map(ControllerMessage.setDrawing)
        case .beginStroke: return try Wire.skippablePayload(RemoteStrokeStart.self, from: data).map(ControllerMessage.beginStroke)
        case .extendStroke: return try Wire.skippablePayload(StrokePoints.self, from: data).map { .extendStroke(id: $0.id, points: $0.points) }
        case .endStroke: return try Wire.skippablePayload(StrokePoints.self, from: data).map { .endStroke(id: $0.id, points: $0.points) }
        case .cancelStroke: return try Wire.skippablePayload(StrokeReference.self, from: data).map { .cancelStroke(id: $0.id) }
        case .clearDrawing: return try Wire.skippablePayload(PageReference.self, from: data).map { .clearDrawing(page: $0.page) }
        case .setCanvas: return try Wire.skippablePayload(CanvasCommand.self, from: data).map { .setCanvas($0.canvas, page: $0.page) }
        case .undoDrawing: return try Wire.skippablePayload(PageReference.self, from: data).map { .undoDrawing(page: $0.page) }
        case .redoDrawing: return try Wire.skippablePayload(PageReference.self, from: data).map { .redoDrawing(page: $0.page) }
        }
    }
}
