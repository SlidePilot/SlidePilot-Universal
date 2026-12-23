import CoreGraphics
import Foundation
import ImageIO
import Observation
import SlidePilotCore
import SlidePilotRemoteProtocol
import SwiftUI

/// Remote mode of one window (REM-07, ADR 0015): connects to a trusted nearby device as its
/// controller, shows one of its presentations and sends the user's commands.
///
/// The protocol runs in a `ControllerSession` actor; `RemoteControllerState` decides what
/// to send. While the window is open, a lost connection is retried, so the controller
/// reconnects when both apps are active again (REM-02).
///
/// Without Pro, each connection the user starts is a 5-minute trial (PRO-04); the retries
/// continue it, and when it ends remote mode goes back to the device list with the offer.
@MainActor
@Observable
final class RemoteControl {
    enum Connection: Equatable {
        /// Not connected to a device; the device list is shown.
        case idle
        /// Connecting for the first time (and pairing, if the host asks for it).
        case connecting
        case connected
        /// The connection was lost or the device is not nearby; trying again.
        case reconnecting
    }

    /// Why remote mode went back to the device list on its own.
    enum Ending: Identifiable {
        /// The device removed this one from its trusted devices (REM-03).
        case trustRemoved(deviceName: String)
        /// The device does not know this one any more; it has to be paired again.
        case pairingRequired(deviceName: String)

        var id: String {
            switch self {
            case .trustRemoved(let name): "trustRemoved-\(name)"
            case .pairingRequired(let name): "pairingRequired-\(name)"
            }
        }
    }

    /// The decoded images of one slide.
    struct Slides {
        let slideIndex: Int
        let current: CGImage?
        /// `nil` on the last slide, where the next slide shows black.
        let next: CGImage?
        /// The notes half of the page in split notes mode.
        let notes: CGImage?
    }

    private(set) var deviceID: InstanceID?
    private(set) var deviceName = ""
    private(set) var connection = Connection.idle
    /// What the host sent. Follows everything but the drawing: that changes with every point of
    /// a stroke, so it has properties of its own below, and views that show none of it stay as
    /// they are (REM-08).
    var state: RemoteControllerState {
        access(keyPath: \.state)
        return machine
    }
    @ObservationIgnored private var machine = RemoteControl.newState()
    private(set) var slides: Slides?
    /// The notes text of the current slide.
    private(set) var notes: AttributedString?
    var ending: Ending?
    /// The purchase offer to show: when remote mode starts for the first time in this launch
    /// and when a trial ends (PRO-04).
    var offer: ProOfferReason?

    // The drawing (REM-08), see `RemoteControl+Drawing.swift`. Copied from `machine` by
    // `publishDrawing()`, each only when it changed.

    /// Whether Draw is offered: a host older than 2.3 sends no drawing.
    private(set) var canDraw = false
    /// This device's draw mode; ends with the selection and the connection.
    private(set) var isDrawing = false
    /// The part of the page the slide images show.
    private(set) var slideSection = RelativeRect.fullPage
    /// The host's drawing of the shown pages, by page index.
    private(set) var drawnPages: [Int: ControllerDrawnPage] = [:]
    private(set) var liveStrokes: [LiveStroke] = []
    private(set) var liveStrokesWithoutOwn: [LiveStroke] = []
    /// The color of this device's new strokes (DRAW-03); black for each selected
    /// presentation, as in a presenter that opens.
    private(set) var color = StrokeColor.black
    /// The color used before the current one (DRAW-11).
    private(set) var previousColor: StrokeColor?
    /// The presentation `color` was chosen for; a reconnect picks it again and keeps the color.
    @ObservationIgnored private var coloredSelection: PresentationID?
    /// Whether two fingers were on the slide since the last touch sequence began; the swipe
    /// beside the slide then leaves that movement to the two-finger swipe (NAV-01).
    @ObservationIgnored var touchesHadTwoFingers = false

    @ObservationIgnored private let remote: RemoteService
    /// The trial of each device this window connects to; `connect(to:)` starts it over.
    @ObservationIgnored private let trials: RemoteTrials<InstanceID>
    /// Changes with every `connect` and `disconnect`; the window restarts `keepConnected()`
    /// for it, so the connection lives exactly as long as the window and its device choice.
    private(set) var connectionID = UUID()
    @ObservationIgnored private var decodeTask: Task<Void, Never>?
    /// The ordered outgoing messages of the running session.
    @ObservationIgnored private var outgoing: AsyncStream<ControllerMessage>.Continuation?
    @ObservationIgnored private var outgoingOwner: UUID?
    @ObservationIgnored private var gestures = RemoteGestureInterpreter()
    /// Starts the pointer of a second touch that stays still, which sends no drag events.
    @ObservationIgnored private var holdCheck: Task<Void, Never>?
    /// Where this device shows the pointer it moves on the host, in the slide's points.
    private(set) var touchPointer: CGPoint?
    /// Tells the newest decoded images from older ones that finish later.
    @ObservationIgnored private var imageSequence = 0

    /// The zoom of the current slide: gestures and commands change it, it follows the host's
    /// (PRE-03). See `RemoteControl+Zoom.swift`.
    let audienceZoom = AudienceZoom()
    /// Turns Reset Time on when the end time of the host's timer passes (TIME-10).
    @ObservationIgnored let endTimeWatch = EndTimeWatch()
    @ObservationIgnored var zoomSync = RemoteZoomSync()
    /// Decides again once a wait of `zoomSync` is over.
    @ObservationIgnored var zoomRecheck: Task<Void, Never>?
    /// When `zoomRecheck` runs; a wait that ends sooner replaces it.
    @ObservationIgnored var zoomRecheckDeadline: ContinuousClock.Instant?
    /// The slide area in pixels; the requested images are larger while zoomed.
    @ObservationIgnored var slideAreaPixels: CGSize?

    init(remote: RemoteService, proStatus: ProStatus) {
        self.remote = remote
        trials = RemoteTrials(reconnects: .untilStartedOver, status: proStatus)
        proStatusChanged(proStatus)
    }

    isolated deinit {
        decodeTask?.cancel()
        holdCheck?.cancel()
        zoomRecheck?.cancel()
        outgoing?.finish()
    }

    // MARK: - Navigation

    /// The screens of the window's navigation stack.
    enum Route: Hashable {
        case presentations
        case slides
    }

    var route: [Route] {
        guard deviceID != nil else { return [] }
        return state.selection == nil ? [.presentations] : [.presentations, .slides]
    }

    /// The navigation stack went back (back button, swipe or Escape).
    func navigate(to newRoute: [Route]) {
        if newRoute.count < 2, state.selection != nil {
            send(update { $0.deselect() })
            slides = nil
            notes = nil
        }
        if newRoute.isEmpty, deviceID != nil {
            disconnect()
        }
    }

    // MARK: - Connection

    /// Connects to a trusted nearby device; pairs first if the device asks for it.
    func connect(to device: RemoteService.Device) {
        disconnect()
        // Connecting again starts a new trial; the retries of `keepConnected()` do not.
        trials.startOver(with: device.id)
        deviceID = device.id
        deviceName = device.name
        connection = .connecting
        connectionID = UUID()
    }

    /// Ends remote mode and goes back to the device list.
    func disconnect() {
        connectionID = UUID()
        decodeTask?.cancel()
        outgoing?.finish()
        outgoing = nil
        outgoingOwner = nil
        deviceID = nil
        connection = .idle
        update { $0 = Self.newState() }
        slides = nil
        notes = nil
        gestures = RemoteGestureInterpreter()
        holdCheck?.cancel()
        holdCheck = nil
        touchPointer = nil
        zoomRecheck?.cancel()
        zoomRecheck = nil
        zoomRecheckDeadline = nil
        zoomSync = RemoteZoomSync()
    }

    /// Remote mode shows the drawing itself, so the host sends slide images without it (REM-08).
    private static func newState() -> RemoteControllerState {
        RemoteControllerState(features: ControllerFeatures(vectorDrawings: true))
    }

    /// Changes `machine` and tells the views.
    @discardableResult
    private func update<Result>(_ change: (inout RemoteControllerState) -> Result) -> Result {
        let result = withMutation(keyPath: \.state) { change(&machine) }
        publishDrawing()
        return result
    }

    private func publishDrawing() {
        if canDraw != machine.canDraw { canDraw = machine.canDraw }
        if isDrawing != machine.isDrawing { isDrawing = machine.isDrawing }
        if slideSection != machine.slideSection { slideSection = machine.slideSection }
        if drawnPages != machine.drawnPages { drawnPages = machine.drawnPages }
        let strokes = machine.liveStrokes
        if liveStrokes != strokes { liveStrokes = strokes }
        let otherStrokes = machine.liveStrokesWithoutOwn
        if liveStrokesWithoutOwn != otherStrokes { liveStrokesWithoutOwn = otherStrokes }
        if let selection = machine.selection, selection != coloredSelection {
            coloredSelection = selection
            color = .black
            previousColor = nil
        }
    }

    private enum SessionEnd {
        /// Try again shortly.
        case retry
        /// Back to the device list.
        case stop
    }

    /// Connects to the chosen device and keeps the connection until the calling task is
    /// cancelled. The window runs it with `.task(id: connectionID)`, so closing the window,
    /// `connect` and `disconnect` end it.
    func keepConnected() async {
        guard let id = deviceID else { return }
        var isFirstAttempt = true
        while !Task.isCancelled {
            if let session = remote.controllerSession(to: id) {
                let end = await run(session, isFirstAttempt: isFirstAttempt)
                if end == .stop || Task.isCancelled {
                    if !Task.isCancelled { disconnect() }
                    return
                }
                isFirstAttempt = false
            }
            if !Task.isCancelled {
                connection = isFirstAttempt ? .connecting : .reconnecting
            }
            // The device is not nearby or the connection was lost; it may come back, e.g.
            // when its app becomes active again.
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func run(_ session: ControllerSession, isFirstAttempt: Bool) async -> SessionEnd {
        let owner = UUID()
        let (messages, continuation) = AsyncStream<ControllerMessage>.makeStream()
        defer {
            continuation.finish()
            remote.removePairingCodes(of: owner)
        }

        async let result = Self.run(session)
        // Sends in the order the messages were made; the session encrypts them in that order.
        async let sent: Void = {
            for await message in messages {
                try? await session.send(message)
            }
        }()

        var end = SessionEnd.retry
        var wasVerified = false
        /// The device whose trial this connection counts for.
        var admittedDevice: InstanceID?
        var hasShownCode = false
        for await event in session.events {
            // Events still buffered when the user went back or picked another device
            // belong to the old connection.
            guard !Task.isCancelled else { break }
            switch event {
            case .peerIdentified(let peer):
                deviceName = peer.deviceName
            case .pairingRequiredByPeer:
                if isFirstAttempt {
                    // The user asked to connect, so pair again, as in Settings ▸ Remote.
                    try? await session.startPairing()
                    guard !Task.isCancelled else { break }
                } else {
                    ending = .pairingRequired(deviceName: deviceName)
                    end = .stop
                    await session.close()
                }
            case .pairingCode(let code):
                hasShownCode = true
                remote.showPairingCode(code, deviceName: deviceName, session: session, owner: owner)
            case .paired:
                remote.trustDidChange()
            case .verified:
                guard let id = deviceID else { break }
                if trials.connectionOpened(by: id) == .refused {
                    // Its trial ended while this connection was set up.
                    showTrialEnd()
                    end = .stop
                    await session.close()
                    continue
                }
                admittedDevice = id
                wasVerified = true
                outgoing = continuation
                outgoingOwner = owner
                update { $0.connectionVerified() }
                slides = nil
                notes = nil
                connection = .connected
            case .message(let message):
                receive(message)
            case .trustRemovedByPeer:
                remote.trustDidChange()
                ending = .trustRemoved(deviceName: deviceName)
                end = .stop
            }
        }
        if outgoingOwner == owner {
            outgoing = nil
            outgoingOwner = nil
            update { $0.connectionLost() }
        }
        // A cancelled connection was replaced by `connect` or `disconnect`; a new trial's
        // record must not count its close.
        if let admittedDevice, !Task.isCancelled {
            trials.connectionClosed(by: admittedDevice)
        }
        continuation.finish()
        await sent
        let error = await result
        guard end == .retry, !wasVerified, !Task.isCancelled, let error else { return end }
        // The connection the user asked for never got verified (cancelled, declined,
        // incompatible, unreachable): tell the user and go back. Later attempts keep trying;
        // a code the user cancelled always goes back.
        guard isFirstAttempt || hasShownCode else { return .retry }
        remote.reportProblem(error, deviceName: deviceName)
        return .stop
    }

    /// Runs a session and returns the error that ended it, if any.
    private nonisolated static func run(_ session: ControllerSession) async -> (any Error)? {
        do {
            try await session.run()
            return nil
        } catch {
            return error
        }
    }

    // MARK: - Trial

    /// Applies the Pro status; offers Pro when remote mode starts, once per launch.
    func proStatusChanged(_ status: ProStatus) {
        trials.statusChanged(status)
        let startOffers = remote.controllerStartOffers
        if startOffers.isDue(.remoteControl), status.showsTrialHint {
            startOffers.markShown(.remoteControl)
            offer = .remoteControlStarted
        }
    }

    /// Shows the end offer; it also says remote is a trial, so no start offer follows in this
    /// launch.
    private func showTrialEnd() {
        remote.controllerStartOffers.markShown(.remoteControl)
        offer = .trialEnded(.remoteControl)
    }

    /// Ends the connection when its trial is over, until the calling task is cancelled. The
    /// window runs it for as long as it is open.
    func enforceTrials() async {
        await trials.run { ended in
            guard let deviceID, ended.contains(deviceID) else { return }
            disconnect()
            showTrialEnd()
        }
    }

    // MARK: - Host content

    private func receive(_ message: HostMessage) {
        let previousStatus = state.status
        switch message {
        case .drawing, .liveStrokes:
            // Nothing outside the drawing changes, so `state` is not reported.
            send(machine.receive(message))
            publishDrawing()
            return
        default:
            send(update { $0.receive(message) })
        }
        switch message {
        case .slideImages(let images) where state.images == images:
            decode(images)
        case .presentationClosed, .presentations:
            if state.selection == nil {
                slides = nil
                notes = nil
            }
        default:
            break
        }
        if state.status?.notesRTF != previousStatus?.notesRTF || state.status == nil {
            notes = state.status?.notesRTF.flatMap(RemoteNotesText.attributedString(from:))
        }
    }

    private func decode(_ images: SlideImages) {
        imageSequence += 1
        let sequence = imageSequence
        decodeTask?.cancel()
        decodeTask = Task {
            let decoded = await Self.decode(images)
            // A newer image or another selection replaced these while they were decoded.
            guard !Task.isCancelled, let decoded, sequence == imageSequence,
                  state.images?.presentationID == images.presentationID else { return }
            slides = decoded
        }
    }

    @concurrent
    private nonisolated static func decode(_ images: SlideImages) async -> Slides? {
        let current = cgImage(images.current)
        guard !Task.isCancelled else { return nil }
        let next = images.next.flatMap(cgImage)
        guard !Task.isCancelled else { return nil }
        return Slides(slideIndex: images.slideIndex, current: current, next: next, notes: images.notes.flatMap(cgImage))
    }

    private nonisolated static func cgImage(_ image: EncodedImage) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(image.data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    // MARK: - Commands

    func select(_ id: PresentationID) {
        slides = nil
        notes = nil
        coloredSelection = nil
        send(update { $0.select(id) })
    }

    func perform(_ command: ControllerCommand) {
        send(state.command(command))
    }

    /// A drawing command of the user (REM-08). Returns whether it was sent.
    @discardableResult
    func draw(_ command: RemoteDrawingCommand) -> Bool {
        sendDrawing { $0.draw(command) }
    }

    /// PencilKit's finished strokes instead of the stroke in progress (ADR 0024).
    @discardableResult
    func addStrokes(_ strokes: [DrawingStroke], drawnOn background: CanvasBackground, onPage page: Int) -> Bool {
        sendDrawing { $0.addStrokes(strokes, drawnOn: background, onPage: page) }
    }

    /// Nothing without a connection: the host would never see the stroke.
    private func sendDrawing(_ change: (inout RemoteControllerState) -> [ControllerMessage]) -> Bool {
        guard outgoing != nil else { return false }
        let messages = change(&machine)
        publishDrawing()
        send(messages)
        return !messages.isEmpty
    }

    func selectColor(_ newColor: StrokeColor) {
        guard newColor != color else { return }
        previousColor = color
        color = newColor
    }

    func switchToPreviousColor() {
        guard let previousColor else { return }
        selectColor(previousColor)
    }

    /// The slide area is `size` points large at `scale` pixels per point.
    func setSlideAreaSize(_ size: CGSize, scale: CGFloat) {
        slideAreaPixels = CGSize(width: size.width * scale, height: size.height * scale)
        requestImageSize()
    }

    /// Asks for images of the slide area's size, larger while zoomed (PRE-03).
    func requestImageSize() {
        guard let slideAreaPixels else { return }
        let zoomScale = zoom == nil ? 1 : RemoteZoomSync.imageScale(for: audienceZoom.target)
        let size = RemoteZoomSync.zoomedImageSize(slideAreaPixels, imageScale: zoomScale)
        send(update { $0.setImageSize(RemoteControllerState.requestedImageSize(width: size.width, height: size.height)) })
    }

    /// A finger (or the mouse) moved on the current slide.
    func touchMoved(start: CGPoint, location: CGPoint, time: Date, slideSize: CGSize) {
        // The host points at the whole slide; a zoomed slide shows part of it (PRE-03).
        let slidePoint = audienceZoom.current.slidePoint(at: CGPoint(
            x: slideSize.width > 0 ? location.x / slideSize.width : 0,
            y: slideSize.height > 0 ? location.y / slideSize.height : 0
        ))
        let position = PointerPosition(x: slidePoint.x, y: slidePoint.y)
        let commands = gestures.moved(start: .init(start), location: .init(location), time: time.timeIntervalSinceReferenceDate, slidePosition: position)
        commands.forEach(perform)
        touchPointer = gestures.isMovingPointer ? location : nil
        scheduleHoldCheck(at: location)
    }

    /// A double tap whose second touch stays still points once it is held (PTR-01, REM-07).
    private func scheduleHoldCheck(at location: CGPoint) {
        guard let deadline = gestures.pointingDeadline else {
            holdCheck?.cancel()
            holdCheck = nil
            return
        }
        holdCheck?.cancel()
        holdCheck = Task { [weak self] in
            let wait = deadline - Date.now.timeIntervalSinceReferenceDate + 0.01
            try? await Task.sleep(for: .seconds(max(wait, 0)))
            guard !Task.isCancelled, let self else { return }
            let commands = self.gestures.held(time: Date.now.timeIntervalSinceReferenceDate)
            commands.forEach(self.perform)
            if self.gestures.isMovingPointer { self.touchPointer = location }
        }
    }

    /// Returns whether the touch ended a plain double tap, which toggles the curtain (CUR-06).
    @discardableResult
    func touchEnded(start: CGPoint, location: CGPoint, time: Date) -> Bool {
        holdCheck?.cancel()
        holdCheck = nil
        touchPointer = nil
        // On a zoomed slide a drag moves the slide instead of changing it, like in the
        // presenter (PRE-03). Asked before the touch ends, while it is still a second touch.
        let changesSlide = slideGestures(on: .remoteSlide, isZoomed: audienceZoom.isZoomed).oneFingerDrag == .changeSlide
        let commands = gestures.ended(start: .init(start), location: .init(location), time: time.timeIntervalSinceReferenceDate)
        commands.filter { changesSlide || ($0 != .nextSlide && $0 != .previousSlide) }.forEach(perform)
        return gestures.endedWithDoubleTap
    }

    /// A pinch started; the touch is no swipe or pointer move.
    func cancelTouch() {
        holdCheck?.cancel()
        holdCheck = nil
        touchPointer = nil
        gestures.cancel().forEach(perform)
    }

    /// The system took the touch away without ending it; ends it like a pinch.
    func touchInterrupted(startedAt start: CGPoint? = nil) {
        guard gestures.isTouching, start.map({ gestures.isTouch(startedAt: .init($0)) }) ?? true else { return }
        cancelTouch()
    }

    /// Whether the current touch is the second touch of a double tap (REM-07).
    var isSecondTouch: Bool { gestures.isSecondTouch }

    private func send(_ messages: [ControllerMessage]) {
        for message in messages {
            outgoing?.yield(message)
        }
    }
}

private extension RemoteGestureInterpreter.Point {
    init(_ point: CGPoint) {
        self.init(x: point.x, y: point.y)
    }
}
