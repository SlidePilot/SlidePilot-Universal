import Observation

/// Keeps the display from sleeping or dimming while it blocks (SET-04).
///
/// The app provides one per platform: an IOPM `NoDisplaySleep` assertion on the Mac and
/// the idle timer on iPad.
@MainActor
public protocol DisplaySleepBlocking: AnyObject {
    var isBlocking: Bool { get set }
}

/// Something that knows whether the audience sees the presentation right now (SET-04).
/// `isShowing` is read inside an observation, so it should be observable state.
@MainActor
public protocol AudienceShowing: AnyObject, Sendable {
    var isShowing: Bool { get }
}

/// The audience screens that show a presentation right now (SET-04): the Mac's presentation
/// windows, also during a break. Each reports itself by an ID while it is shown.
@MainActor
@Observable
public final class AudienceScreens: AudienceShowing {
    private var shown: Set<String> = []

    public init() {}

    /// `true` while at least one audience screen shows the presentation.
    public var isShowing: Bool { !shown.isEmpty }

    public func show(_ id: String) {
        shown.insert(id)
    }

    public func hide(_ id: String) {
        shown.remove(id)
    }
}

/// Keeps the display awake for as long as it lives (SET-04): always while an audience screen
/// shows the presentation, and the rest of the time if Keep display awake is on.
///
/// The app owns one for its whole run. Releasing the
/// keeper stops following the setting and lets the display sleep again.
@MainActor
public final class DisplayAwakeKeeper {
    private let blocker: any DisplaySleepBlocking
    private var observation: Task<Void, Never>?

    /// `audience` is the Mac's `AudienceScreens` or the iPad's `ExternalDisplayStatus`.
    public init(
        settings: AppSettings,
        blocker: any DisplaySleepBlocking,
        audience: (any AudienceShowing)? = nil
    ) {
        self.blocker = blocker
        // Applied right away, so the display is kept awake from launch on.
        blocker.isBlocking = Self.keepsAwake(settings: settings, audience: audience)
        // A closure literal that captures only sendable references: Swift 6.3 crashed on a
        // stored closure that wraps another one here.
        observation = Task { [blocker] in
            for await keepsAwake in Observations({ Self.keepsAwake(settings: settings, audience: audience) }) {
                // A value queued before the keeper went must not block again after its deinit.
                guard !Task.isCancelled else { break }
                blocker.isBlocking = keepsAwake
            }
        }
    }

    /// Both are read every time, so both stay observed.
    private static func keepsAwake(settings: AppSettings, audience: (any AudienceShowing)?) -> Bool {
        let isShown = audience?.isShowing ?? false
        return settings.keepsDisplayAwake || isShown
    }

    isolated deinit {
        observation?.cancel()
        blocker.isBlocking = false
    }
}
