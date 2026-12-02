import CoreGraphics

/// Keeps a remote controller's zoom and the host's audience zoom in step (PRE-03, REM-07).
///
/// The controller zooms its own `AudienceZoom` with the presenter's gestures and commands and
/// sends the result; the host shows it and reports its zoom back, also when it zooms itself.
/// This decides what to send, at most every `sendInterval`, and when a reported zoom is shown:
/// not while the controller's own gesture runs, whose older values the host still echoes.
public struct RemoteZoomSync: Sendable {
    /// What to do with a change.
    public enum Action: Sendable, Equatable {
        case none
        /// Send the zoom to the host now.
        case send
        /// Show the host's zoom on the controller.
        case show(SlideZoom)
        /// Decide again after this long, with the newest values.
        case wait(Duration)
    }

    /// At most about 30 zoom messages a second while a gesture runs.
    public static let sendInterval = Duration.milliseconds(33)
    /// The host's reports are ignored this long after the controller's last change, so its
    /// echoes of a running pinch do not pull the slide back.
    public static let echoDelay = Duration.milliseconds(500)
    /// The longest side of a slide image requested while zoomed; the host renders at most
    /// that (REM-04).
    public static let maximumImageLength = 4096.0

    /// The zoom both sides agree on: sent last or reported last.
    private var known: SlideZoom?
    private var lastSend: ContinuousClock.Instant?
    private var lastLocalChange: ContinuousClock.Instant?

    public init() {}

    /// The controller's zoom changed to `zoom`, by a gesture or a command.
    public mutating func localChanged(to zoom: SlideZoom, at now: ContinuousClock.Instant) -> Action {
        // Nothing new, e.g. the host's zoom that was just shown.
        guard zoom != known else { return .none }
        lastLocalChange = now
        if let lastSend, now - lastSend < Self.sendInterval {
            return .wait(Self.sendInterval - (now - lastSend))
        }
        lastSend = now
        known = zoom
        return .send
    }

    /// The host reported `host`; `nil` while it reports none (another presentation, a
    /// reconnect, a host older than 2.1). `local` is where the controller's zoom ends.
    public mutating func hostChanged(to host: SlideZoom?, local: SlideZoom, at now: ContinuousClock.Instant) -> Action {
        guard let host else {
            known = nil
            lastLocalChange = nil
            return local.isZoomed ? .show(SlideZoom()) : .none
        }
        if let lastLocalChange, now - lastLocalChange < Self.echoDelay {
            return .wait(Self.echoDelay - (now - lastLocalChange))
        }
        known = host
        return host == local ? .none : .show(host)
    }

    /// How much larger than the slide area to request the slide images for `zoom`: whole
    /// steps, so a pinch asks for new images only a few times.
    public static func imageScale(for zoom: SlideZoom) -> Double {
        zoom.scale.rounded(.up)
    }

    /// `pixels` (width, height) magnified by `imageScale`, with the longest side at most
    /// `maximumImageLength`, but never smaller than `pixels`.
    public static func zoomedImageSize(_ pixels: CGSize, imageScale: Double) -> CGSize {
        let longest = max(pixels.width, pixels.height)
        guard longest > 0, imageScale > 1 else { return pixels }
        let factor = max(min(imageScale, maximumImageLength / longest), 1)
        return CGSize(width: pixels.width * factor, height: pixels.height * factor)
    }
}
