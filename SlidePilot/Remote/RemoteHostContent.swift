import CoreGraphics
import Foundation
import SlidePilotCore
import SlidePilotRemoteProtocol
import SlidePilotRendering

extension PresentationSession {
    /// What a remote controller sees of this document (REM-04), with the app-wide timer
    /// warnings (TIME-08).
    func hostedPresentation(timerWarnings: TimerWarningThresholds) -> HostedPresentation {
        var hosted = hostedContent(timerWarnings: timerWarnings)
        hosted.liveStrokes = drawing.drawings.liveStrokes
        return hosted
    }

    /// The same without the strokes in progress. They change far more often than the rest, so
    /// `RemoteService` watches them on their own.
    func hostedContent(timerWarnings: TimerWarningThresholds) -> HostedPresentation {
        let drawings = drawing.drawings
        return HostedPresentation(
            id: PresentationID(rawValue: id),
            title: title,
            slideIndex: currentPage,
            slideCount: position.pageCount,
            curtain: RemoteCurtain(curtainState),
            notesRTF: remoteNotesRTF,
            contentVersion: contentVersion,
            // Only committed strokes: baked into images they are resent once a stroke ends.
            currentDrawing: drawings.drawing(onPage: currentPage),
            nextDrawing: currentPage + 1 < position.pageCount ? drawings.drawing(onPage: currentPage + 1) : nil,
            counter: slideNumbers?.counter(ofPage: currentPage),
            timer: timer,
            // Where a running animation ends, so the controller gets it once.
            zoom: zoom.target,
            timerWarnings: timerWarnings,
            currentDrawingHistory: HostedDrawingHistory(of: drawings, page: currentPage),
            nextDrawingHistory: HostedDrawingHistory(of: drawings, page: currentPage + 1),
            slideSection: audienceRegion.drawingSection
        )
    }

    /// The notes the controller shows as text: the embedded notes in Embedded mode
    /// (NOTES-15), the text notes otherwise.
    private var remoteNotesRTF: Data? {
        guard notesDisplay.showsEmbeddedNotes else { return notes.rtf(forPage: currentPage) }
        return embeddedNotesRTF(forPage: currentPage)
    }

    /// Applies a command of a verified controller (REM-05). "Next slide" starts the time on
    /// its first use like the presenter's own (TIME-05); slide changes show the whole slide
    /// like the host's own (PRE-03).
    func perform(_ command: HostCommand) {
        switch command {
        case .nextSlide: nextSlideCommand()
        case .previousSlide: showPreviousPage()
        case .setCurtain(let remote): curtainState.apply(remote)
        case .pointerMoved(let position): remotePointerLocation = CGPoint(x: position.x, y: position.y)
        case .pointerFinished: remotePointerLocation = nil
        case .setTimeRunning(let running): timer.setRunning(running)
        case .resetTime: timer.resetTime()
        // Limited to what Set Timer offers (23:59:59).
        case .setTimer(let seconds): timer.setTimer(seconds: TimerDurationComponents(totalSeconds: seconds).totalSeconds)
        case .turnOffTimer: timer.turnOffTimer()
        // Limited to what Set Timer offers: the next occurrence of a time of day (TIME-10).
        case .setEndTime(let endTime):
            guard endTime.timeIntervalSinceNow <= TimerEndTime.longestTimeAhead else { return }
            timer.setEndTime(endTime)
        case .setZoom(let newZoom, let animated): zoom.show(newZoom, animated: animated && !AudienceZoomMotion.isReduced)
        }
    }
}

/// Renders the slide images a controller asked for from the render cache (PRE-02) and
/// compresses them, off the main actor.
enum RemoteSlideImages {
    /// The current and next slide show the audience's half with its drawing; the notes half
    /// is sent only with split notes, otherwise the controller shows the text notes (REM-04,
    /// NOTES-02). The notes half has no drawing, like in the presenter (DRAW-01).
    /// `nil` if a slide cannot be rendered, e.g. after the deck got shorter.
    @concurrent
    nonisolated static func render(
        _ request: SlideImageRequest, from cache: RenderCache, audience: PageRegion, notes notesRegion: PageRegion?
    ) async -> SlideImages? {
        let box = box(of: request)
        do {
            let current = try await encoded(
                cache.image(page: request.slideIndex, region: audience, fitting: box),
                drawing: request.currentDrawing
            )
            var next: EncodedImage?
            if let nextIndex = request.nextSlideIndex {
                next = try await encoded(
                    cache.image(page: nextIndex, region: audience, fitting: box),
                    drawing: request.nextDrawing
                )
            }
            var notes: EncodedImage?
            if let notesRegion {
                notes = try await encoded(cache.image(page: request.slideIndex, region: notesRegion, fitting: box))
            }
            return SlideImages(presentationID: request.presentationID, slideIndex: request.slideIndex, current: current, next: next, notes: notes)
        } catch {
            return nil
        }
    }

    nonisolated static func box(of request: SlideImageRequest) -> SlidePilotRendering.PixelSize {
        .init(width: request.size.width, height: request.size.height)
    }

    private nonisolated static func encoded(
        _ slide: RenderedSlide, drawing: PageDrawing? = nil
    ) throws -> EncodedImage {
        var image = slide.image
        if let drawing {
            image = DrawingRenderer.composite(drawing, onto: image, section: slide.region.drawingSection) ?? image
        }
        return EncodedImage(
            format: .jpeg,
            pixelWidth: image.width,
            pixelHeight: image.height,
            data: try SlideImageEncoder.jpeg(image)
        )
    }
}
