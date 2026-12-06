import SlidePilotCore
import SwiftUI

/// The remote zooms the host's audience view with the presenter's zoom input, button and
/// commands (PRE-03, REM-07, #291). They change `audienceZoom`, which is sent to the host;
/// the host's zoom, also one it changes itself, is shown here. `RemoteZoomSync` decides when.
extension RemoteControl: AudienceZoomTarget {
    var isEditingNotes: Bool { false }
    var isPointerShown: Bool { false }
    /// The second touch of a double tap does not move the slide, also before it points:
    /// the pan would begin first and end the touch (PTR-06, REM-07).
    var pansZoomWithDrag: Bool { !isSecondTouch }

    /// Whether the host shares its zoom; a host older than 2.1 does not.
    var canZoom: Bool { zoom != nil }

    /// `audienceZoom` changed: by a gesture, a command or the host's zoom shown here.
    /// `isRecheck` when a wait is over rather than the zoom changing now.
    func localZoomChanged(isRecheck: Bool = false) {
        let target = audienceZoom.target
        // A command animates here and on the host; a gesture follows the fingers on both.
        let isAnimated = target != audienceZoom.current
        let action = zoomSync.localChanged(to: target, at: .now)
        switch action {
        case .send:
            setZoom(target, animated: isAnimated)
            // The host drops a zoom meant for a slide it no longer shows and reports nothing
            // new; once its echoes are over, its zoom is shown here again.
            recheckZoom(after: RemoteZoomSync.echoDelay)
        case .wait(let delay):
            recheckZoom(after: delay)
        case .none, .show:
            return
        }
        // A pinch or a drag that zooms is no swipe and ends the pointer (REM-07). A recheck
        // comes later and must not end a touch that started since.
        if !isAnimated, !isRecheck {
            cancelTouch()
        }
        requestImageSize()
    }

    /// The host reported another zoom, or none.
    func hostZoomChanged() {
        let action = zoomSync.hostChanged(to: zoom, local: audienceZoom.target, at: .now)
        switch action {
        case .show(let hostZoom):
            audienceZoom.show(hostZoom, animated: !AudienceZoomMotion.isReduced)
            requestImageSize()
        case .wait(let delay):
            recheckZoom(after: delay)
        case .none, .send:
            break
        }
    }

    /// Decides again with the newest values once a gesture has rested or the next message
    /// may be sent.
    /// One pending recheck, at the earliest deadline asked for: it decides everything again
    /// and asks for the next wait if one is still needed.
    private func recheckZoom(after delay: Duration) {
        let deadline = ContinuousClock.now + delay
        if zoomRecheck != nil, let zoomRecheckDeadline, zoomRecheckDeadline <= deadline { return }
        zoomRecheck?.cancel()
        zoomRecheckDeadline = deadline
        zoomRecheck = Task { [weak self] in
            try? await Task.sleep(until: deadline)
            guard !Task.isCancelled, let self else { return }
            zoomRecheck = nil
            zoomRecheckDeadline = nil
            localZoomChanged(isRecheck: true)
            hostZoomChanged()
        }
    }
}

extension View {
    /// Keeps the remote's zoom and the host's in step while the slides are shown.
    func remoteZoomSync(_ control: RemoteControl) -> some View {
        background { RemoteZoomSyncView(control: control) }
    }
}

/// Its own view, so a running pinch updates only this view and the current slide.
private struct RemoteZoomSyncView: View {
    let control: RemoteControl

    var body: some View {
        Color.clear
            .onChange(of: control.audienceZoom.target) { control.localZoomChanged() }
            .onChange(of: control.zoom, initial: true) { control.hostZoomChanged() }
            .accessibilityHidden(true)
    }
}
