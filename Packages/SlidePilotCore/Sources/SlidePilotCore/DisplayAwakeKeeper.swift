import Observation

/// Keeps the display from sleeping or dimming while it blocks (SET-04).
///
/// The app provides one per platform: an IOPM `NoDisplaySleep` assertion on the Mac and
/// the idle timer on iPad.
@MainActor
public protocol DisplaySleepBlocking: AnyObject {
    var isBlocking: Bool { get set }
}

/// The audience screens that show a presentation right now (SET-04): the Mac's presentation
/// windows or the iPad's external display, also during a break. Each reports itself by an
/// ID while it is shown.
@MainActor
@Observable
public final class AudienceScreens {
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
/// The app owns one for its whole run, like the old app's `AwakeManager`. Releasing the
/// keeper stops following the setting and lets the display sleep again.
@MainActor
public final class DisplayAwakeKeeper {
    private let blocker: any DisplaySleepBlocking
    private var observation: Task<Void, Never>?

    /// `isAudienceShown` is read inside an observation, so it may read any observable state
    /// (e.g. `AudienceScreens.isShowing` or the iPad's external display status).
    public init(
        settings: AppSettings,
        blocker: any DisplaySleepBlocking,
        isAudienceShown: @escaping @MainActor () -> Bool = { false }
    ) {
        self.blocker = blocker
        let keepsAwake: @MainActor @Sendable () -> Bool = {
            // Both are read every time, so both stay observed.
            let isShown = isAudienceShown()
            return settings.keepsDisplayAwake || isShown
        }
        // Applied right away, so the display is kept awake from launch on.
        blocker.isBlocking = keepsAwake()
        observation = Task { [blocker] in
            for await keepsAwake in Observations(keepsAwake) {
                // A value queued before the keeper went must not block again after its deinit.
                guard !Task.isCancelled else { break }
                blocker.isBlocking = keepsAwake
            }
        }
    }

    isolated deinit {
        observation?.cancel()
        blocker.isBlocking = false
    }
}
