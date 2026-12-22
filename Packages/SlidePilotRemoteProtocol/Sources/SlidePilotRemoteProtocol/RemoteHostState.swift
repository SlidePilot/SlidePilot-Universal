import Foundation
import SlidePilotCore

/// What the host shows of one open presentation, as far as controllers need it (REM-04).
public struct HostedPresentation: Sendable, Equatable {
    public var id: PresentationID
    /// The document's display name.
    public var title: String
    /// Zero-based index of the current slide.
    public var slideIndex: Int
    public var slideCount: Int
    /// The slide number the host shows, if it is not the page number (NAV-10).
    public var counter: SlideCounter?
    public var curtain: RemoteCurtain
    /// RTF notes of the current slide; `nil` if it has none.
    public var notesRTF: Data?
    /// Changes whenever the slide images change without a page change, e.g. after a reload
    /// (DOC-08). Split notes (#28) bump it when the notes position changes.
    public var contentVersion: Int
    /// The drawings of the current and the next slide, `nil` when a page has none. The slide
    /// images show them, so a changed drawing resends the images (REM-04, DRAW-01), except to
    /// controllers that get the drawing as vectors (REM-08).
    public var currentDrawing: PageDrawing?
    public var nextDrawing: PageDrawing?
    /// What undo and redo would act on, for controllers that draw (REM-08), like the two
    /// properties below.
    public var currentDrawingHistory: HostedDrawingHistory
    public var nextDrawingHistory: HostedDrawingHistory
    /// The strokes in progress of all sources.
    public var liveStrokes: [DrawingSource: LiveStroke]
    /// The part of the page the slide images show: the audience half with split notes.
    public var slideSection: RelativeRect
    /// The stopwatch or timer (TIME-02 to TIME-04). Its measured time is taken when the
    /// message is sent (`HostAction.sendTime`), so it changes only on commands.
    public var timer: PresentationTimer
    /// What the audience sees of the current slide (PRE-03).
    public var zoom: SlideZoom
    /// The host's timer warnings (TIME-08), sent with the time so the controller warns at the
    /// same moments (#299).
    public var timerWarnings: TimerWarningThresholds

    public init(
        id: PresentationID, title: String, slideIndex: Int, slideCount: Int, curtain: RemoteCurtain, notesRTF: Data?,
        contentVersion: Int, currentDrawing: PageDrawing? = nil, nextDrawing: PageDrawing? = nil, counter: SlideCounter? = nil,
        timer: PresentationTimer = PresentationTimer(), zoom: SlideZoom = SlideZoom(),
        timerWarnings: TimerWarningThresholds = .default,
        currentDrawingHistory: HostedDrawingHistory = HostedDrawingHistory(),
        nextDrawingHistory: HostedDrawingHistory = HostedDrawingHistory(),
        liveStrokes: [DrawingSource: LiveStroke] = [:], slideSection: RelativeRect = .fullPage
    ) {
        self.id = id
        self.title = title
        self.slideIndex = slideIndex
        self.slideCount = slideCount
        self.curtain = curtain
        self.notesRTF = notesRTF
        self.contentVersion = contentVersion
        self.currentDrawing = currentDrawing?.isEmpty == false ? currentDrawing : nil
        self.nextDrawing = nextDrawing?.isEmpty == false ? nextDrawing : nil
        self.counter = counter
        self.timer = timer
        self.zoom = zoom
        self.timerWarnings = timerWarnings
        self.currentDrawingHistory = currentDrawingHistory
        self.nextDrawingHistory = nextDrawingHistory
        self.liveStrokes = liveStrokes
        self.slideSection = slideSection
    }

    var summary: PresentationSummary {
        PresentationSummary(id: id, title: title, slideCount: slideCount)
    }

    var status: PresentationStatus {
        PresentationStatus(
            presentationID: id, slideIndex: slideIndex, slideCount: slideCount, curtain: curtain, notesRTF: notesRTF,
            counter: counter.map(RemoteSlideCounter.init)
        )
    }
}

/// The changes undo and redo would act on for one page (DRAW-08); `nil` when there is none.
public struct HostedDrawingHistory: Sendable, Equatable {
    public var undo: DrawingChange?
    public var redo: DrawingChange?

    public init(undo: DrawingChange? = nil, redo: DrawingChange? = nil) {
        self.undo = undo
        self.redo = redo
    }
}

/// The slide images one controller needs. The host renders them and sends `SlideImages`.
public struct SlideImageRequest: Sendable, Equatable {
    public let presentationID: PresentationID
    public let slideIndex: Int
    /// The following slide, or `nil` on the last slide (the controller shows black).
    public let nextSlideIndex: Int?
    /// At least this size; the controller scales the images down itself (PRE-02).
    public let size: PixelSize
    public let contentVersion: Int
    /// Drawn onto the current and the next slide image; `nil` for none.
    public let currentDrawing: PageDrawing?
    public let nextDrawing: PageDrawing?

    public init(
        presentationID: PresentationID, slideIndex: Int, nextSlideIndex: Int?, size: PixelSize, contentVersion: Int,
        currentDrawing: PageDrawing? = nil, nextDrawing: PageDrawing? = nil
    ) {
        self.presentationID = presentationID
        self.slideIndex = slideIndex
        self.nextSlideIndex = nextSlideIndex
        self.size = size
        self.contentVersion = contentVersion
        self.currentDrawing = currentDrawing
        self.nextDrawing = nextSlideIndex == nil ? nil : nextDrawing
    }
}

/// A command of a controller for the presentation it selected (REM-05).
public enum HostCommand: Sendable, Equatable {
    case nextSlide
    case previousSlide
    case setCurtain(RemoteCurtain)
    case pointerMoved(PointerPosition)
    case pointerFinished
    case setTimeRunning(Bool)
    case resetTime
    /// Whole seconds; zero turns the timer off (TIME-03).
    case setTimer(seconds: Int)
    case turnOffTimer
    /// Counts down to this point in time (TIME-10). The host ignores one that is not in the
    /// future or farther away than the Set Timer sheet can set.
    case setEndTime(Date)
    case setZoom(SlideZoom, animated: Bool)
}

/// What the host does next, in this order.
public enum HostAction<Controller: Hashable & Sendable>: Sendable, Equatable {
    /// Sends a message to a verified controller.
    case send(HostMessage, to: Controller)
    /// Renders slide images and sends them to a verified controller.
    case sendImages(SlideImageRequest, to: Controller)
    /// Sends `HostMessage.time` with the time measured when it is sent, not when it was
    /// queued, so a message waiting behind slide images is still exact (TIME-07). The
    /// warnings go with it (TIME-08).
    case sendTime(PresentationTimer, warnings: TimerWarningThresholds = .default, of: PresentationID, to: Controller)
    /// Applies a controller's command to a presentation.
    case perform(HostCommand, on: PresentationID)
    /// Applies a controller's drawing command to a presentation, with the controller's
    /// drawing source (REM-08). After carrying out the whole list of actions, not in between,
    /// the app calls `RemoteHostState.update` with the presentations as they are then, even
    /// if nothing changed: that settles the strokes.
    case performDrawing(RemoteDrawingCommand, from: Controller, on: PresentationID)
}

/// Decides what the host sends to its verified controllers and which of their commands it
/// applies (REM-04, REM-05). Has no I/O: the app feeds it the open presentations and the
/// controllers' messages and carries out the returned actions in order.
///
/// Only controllers passed to `controllerVerified` get content or may send commands (REM-06);
/// messages of any other controller are ignored.
///
/// Strokes in progress are sent at a limited rate (`HostDrawingState`): the calls take the
/// current time, and `nextLiveStrokesSend` says when to call `sendDueLiveStrokes`.
public struct RemoteHostState<Controller: Hashable & Sendable>: Sendable {
    public typealias Action = HostAction<Controller>

    private struct ControllerState: Sendable {
        var selection: PresentationID?
        var imageSize = PixelSize(width: 1, height: 1)
        var sentStatus: PresentationStatus?
        var sentImages: SlideImageRequest?
        var sentTimer: PresentationTimer?
        var sentTimerWarnings: TimerWarningThresholds?
        var sentZoom: SlideZoom?
        var drawing: HostDrawingState
    }

    private var presentations: [HostedPresentation] = []
    /// Verified controllers in the order they were verified, so actions are predictable.
    private var controllerOrder: [Controller] = []
    private var controllers: [Controller: ControllerState] = [:]

    /// The largest image side the host renders, so a controller cannot make it render
    /// huge images. 4096 px is more than any display needs for one slide.
    public static var maxImageSide: Int { 4096 }

    public init() {}

    /// Whether `controller` is verified and still connected.
    public func isVerified(_ controller: Controller) -> Bool {
        controllers[controller] != nil
    }

    /// The presentation `controller` selected, if any.
    public func selection(of controller: Controller) -> PresentationID? {
        controllers[controller]?.selection
    }

    /// A controller proved its pairing key: it gets the list of open presentations.
    ///
    /// `drawingSource` is the source the app draws with for this controller (REM-08). Without
    /// one the controller cannot draw and gets slide images with the drawing, whatever its
    /// features are.
    public mutating func controllerVerified(_ controller: Controller, drawingSource: DrawingSource? = nil) -> [Action] {
        if controllers[controller] == nil {
            controllerOrder.append(controller)
        }
        controllers[controller] = ControllerState(drawing: HostDrawingState(source: drawingSource))
        return [.send(.presentations(presentations.map(\.summary)), to: controller)]
    }

    /// The controller's connection ended or its trust was removed. A pointer it left on its
    /// presentation is hidden, and it stops drawing.
    public mutating func controllerLeft(_ controller: Controller) -> [Action] {
        guard var state = controllers.removeValue(forKey: controller) else { return [] }
        controllerOrder.removeAll { $0 == controller }
        guard let selection = state.selection else { return [] }
        return [.perform(.pointerFinished, on: selection)] + stopDrawing(of: controller, &state)
    }

    /// The open presentations changed (opened, closed, page, curtain, notes, drawing, reload),
    /// or the app performed drawing commands. `newPresentations` must be read after the last
    /// performed command: strokes that ended count as settled now, and a stroke in progress
    /// that is missing counts as dropped by the host (ADR 0024).
    public mutating func update(_ newPresentations: [HostedPresentation], at now: ContinuousClock.Instant = .now) -> [Action] {
        let listChanged = newPresentations.map(\.summary) != presentations.map(\.summary)
        presentations = newPresentations
        var actions: [Action] = []
        for controller in controllerOrder {
            if listChanged {
                actions.append(.send(.presentations(presentations.map(\.summary)), to: controller))
            }
            if let selection = controllers[controller]?.selection, let presentation = presentation(selection) {
                controllers[controller]?.drawing.settle(with: presentation)
            }
            actions += refresh(controller, at: now)
        }
        return actions
    }

    /// Whether a controller gets strokes in progress. While none does, the app may skip `update`
    /// when only those changed, but then calls it before it passes on a selection, which can
    /// turn them on: a skipped change could be a stroke that no longer exists.
    public var needsLiveStrokes: Bool {
        controllers.values.contains { $0.selection != nil && $0.drawing.sendsVectors }
    }

    /// When strokes in progress that the rate limit held back are due; `nil` if none are. The
    /// app calls `sendDueLiveStrokes` then, so the last state always arrives.
    public var nextLiveStrokesSend: ContinuousClock.Instant? {
        controllers.values.compactMap(\.drawing.liveStrokesDue).min()
    }

    /// Sends the strokes in progress that were held back and are due at `now`.
    public mutating func sendDueLiveStrokes(at now: ContinuousClock.Instant = .now) -> [Action] {
        var actions: [Action] = []
        for controller in controllerOrder {
            guard let due = controllers[controller]?.drawing.liveStrokesDue, due <= now,
                  let selection = controllers[controller]?.selection, let presentation = presentation(selection) else { continue }
            let messages = controllers[controller]?.drawing.liveStrokeMessages(for: presentation, at: now) ?? []
            actions += messages.map { .send($0, to: controller) }
        }
        return actions
    }

    /// A message of a controller. Ignored unless the controller is verified.
    public mutating func receive(
        _ message: ControllerMessage, from controller: Controller, at now: ContinuousClock.Instant = .now
    ) -> [Action] {
        guard var state = controllers[controller] else { return [] }
        switch message {
        case .selectPresentation(let id, let size, let features):
            guard presentation(id) != nil else {
                // Closed in the meantime; the controller picks again from the list. It left
                // its old selection, so it no longer draws there.
                return receive(.setDrawing(false), from: controller, at: now) + [.send(.presentationClosed(id), to: controller)]
            }
            let stop = stopDrawing(of: controller, &state)
            // A pointer left on the previous presentation is hidden.
            let leftPointer: [Action] = state.selection.map { $0 == id ? [] : [.perform(.pointerFinished, on: $0)] } ?? []
            state = ControllerState(selection: id, imageSize: Self.limited(size), drawing: state.drawing)
            state.drawing.select(features: features)
            controllers[controller] = state
            return leftPointer + stop + refresh(controller, at: now)
        case .setImageSize(let size):
            state.imageSize = Self.limited(size)
            controllers[controller] = state
            return refresh(controller, at: now)
        case .nextSlide: return command(.nextSlide, from: state)
        case .previousSlide: return command(.previousSlide, from: state)
        case .setCurtain(let curtain): return command(.setCurtain(curtain), from: state)
        case .pointerMoved(let position): return command(.pointerMoved(position), from: state)
        case .pointerFinished: return command(.pointerFinished, from: state)
        case .setTimeRunning(let running): return command(.setTimeRunning(running), from: state)
        case .resetTime: return command(.resetTime, from: state)
        case .setTimer(let seconds): return command(.setTimer(seconds: seconds), from: state)
        case .turnOffTimer: return command(.turnOffTimer, from: state)
        case .setEndTime(let seconds):
            // A value no date can hold is dropped here; the host checks the range on its clock.
            guard seconds.isFinite, abs(seconds) < 1e11 else { return [] }
            return command(.setEndTime(Date(timeIntervalSince1970: seconds)), from: state)
        case .setZoom(let zoom, let slideIndex, let animated):
            // Meant for a slide the host no longer shows: a slide change shows the whole
            // slide (PRE-03).
            guard let selection = state.selection,
                  presentation(selection)?.slideIndex == slideIndex else { return [] }
            return command(.setZoom(zoom.slideZoom, animated: animated), from: state)
        case .setDrawing, .beginStroke, .extendStroke, .endStroke, .cancelStroke, .clearDrawing, .setCanvas, .undoDrawing,
             .redoDrawing:
            guard let selection = state.selection, let presentation = presentation(selection) else { return [] }
            let answer = state.drawing.receive(message, slideCount: presentation.slideCount)
            controllers[controller] = state
            let update: [Action] = answer.update.map { [.send(.drawing(selection, $0), to: controller)] } ?? []
            return answer.commands.map { .performDrawing($0, from: controller, on: selection) } + update
        }
    }

    // MARK: - Private

    private func presentation(_ id: PresentationID) -> HostedPresentation? {
        presentations.first { $0.id == id }
    }

    /// Ends the drawing of a controller that leaves its selection: its source stops, which
    /// also cancels its stroke in progress.
    private func stopDrawing(of controller: Controller, _ state: inout ControllerState) -> [Action] {
        guard let selection = state.selection, state.drawing.endSelection() else { return [] }
        return [.performDrawing(.stopDrawing, from: controller, on: selection)]
    }

    /// Scales `size` down, keeping its aspect ratio, so no side exceeds `maxImageSide`.
    private static func limited(_ size: PixelSize) -> PixelSize {
        let longest = max(size.width, size.height)
        guard longest > maxImageSide else { return size }
        let scale = Double(maxImageSide) / Double(longest)
        return PixelSize(width: Int((Double(size.width) * scale).rounded()), height: Int((Double(size.height) * scale).rounded()))
    }

    private func command(_ command: HostCommand, from state: ControllerState) -> [Action] {
        guard let selection = state.selection else { return [] }
        return [.perform(command, on: selection)]
    }

    /// Sends what changed for the controller's selection since the last time.
    private mutating func refresh(_ controller: Controller, at now: ContinuousClock.Instant) -> [Action] {
        guard var state = controllers[controller], let selection = state.selection else { return [] }
        guard let presentation = presentation(selection) else {
            // The document is gone with its drawing, so nothing is left to stop.
            _ = state.drawing.endSelection()
            controllers[controller] = ControllerState(imageSize: state.imageSize, drawing: state.drawing)
            return [.send(.presentationClosed(selection), to: controller)]
        }
        var actions: [Action] = []
        let status = presentation.status
        if status != state.sentStatus {
            state.sentStatus = status
            actions.append(.send(.status(status), to: controller))
        }
        // Before the images, so they do not wait while the images render.
        if presentation.timer != state.sentTimer || presentation.timerWarnings != state.sentTimerWarnings {
            state.sentTimer = presentation.timer
            state.sentTimerWarnings = presentation.timerWarnings
            actions.append(.sendTime(presentation.timer, warnings: presentation.timerWarnings, of: selection, to: controller))
        }
        if presentation.zoom != state.sentZoom {
            state.sentZoom = presentation.zoom
            actions.append(.send(.zoom(selection, RemoteZoom(presentation.zoom)), to: controller))
        }
        // Also before the images, so the drawing of a new slide is there when it appears.
        actions += state.drawing.messages(for: presentation, at: now).map { .send($0, to: controller) }
        let bakesDrawing = !state.drawing.sendsVectors
        let images = SlideImageRequest(
            presentationID: selection,
            slideIndex: presentation.slideIndex,
            nextSlideIndex: presentation.slideIndex + 1 < presentation.slideCount ? presentation.slideIndex + 1 : nil,
            size: state.imageSize,
            contentVersion: presentation.contentVersion,
            currentDrawing: bakesDrawing ? presentation.currentDrawing : nil,
            nextDrawing: bakesDrawing ? presentation.nextDrawing : nil
        )
        if images != state.sentImages {
            state.sentImages = images
            actions.append(.sendImages(images, to: controller))
        }
        controllers[controller] = state
        return actions
    }
}
