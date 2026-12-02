import SlidePilotCore
import SwiftUI

/// The remote zooms the host's audience view with the presenter's zoom input, button and
/// commands (PRE-03, REM-07, #291). They change `audienceZoom`, which is sent to the host;
/// the host's zoom, also one it changes itself, is shown here. `RemoteZoomSync` decides when.
extension RemoteControl: AudienceZoomTarget {
    var isEditingNotes: Bool { false }
    var isPointerShown: Bool { false }
    /// A drag that moves the pointer does not move the slide.
    var pansZoomWithDrag: Bool { !isMovingPointer }

    /// Whether the host shares its zoom; a host older than 2.1 does not.
    var canZoom: Bool { zoom != nil }

    /// `audienceZoom` changed: by a gesture, a command or the host's zoom shown here.
    func localZoomChanged() {
        let target = audienceZoom.target
        // A command animates here and on the host; a gesture follows the fingers on both.
        let isAnimated = target != audienceZoom.current
        let action = zoomSync.localChanged(to: target, at: .now)
        switch action {
        case .send:
            setZoom(target, animated: isAnimated)
        case .wait(let delay):
            recheckZoom(after: delay)
        case .none, .show:
            return
        }
        // A pinch or a drag that zooms is no swipe and ends the pointer (REM-07).
        if !isAnimated {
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
    private func recheckZoom(after delay: Duration) {
        guard zoomRecheck == nil else { return }
        zoomRecheck = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            zoomRecheck = nil
            localZoomChanged()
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
