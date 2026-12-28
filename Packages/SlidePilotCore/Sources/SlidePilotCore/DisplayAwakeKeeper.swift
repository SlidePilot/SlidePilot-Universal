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

/// The audience screens that show a presentation right now, also during a break: all of the Mac's
/// presentation windows (SET-04), or those of one document (SYNC-02). Each reports itself by an ID
/// while it is shown.
@MainActor
@Observable
public final class AudienceScreens: AudienceShowing {
    /// `true` while at least one audience screen shows the presentation, and for the grace period
    /// after the last one went away.
    public private(set) var isShowing = false

    @ObservationIgnored private var shown: Set<String> = []
    @ObservationIgnored private let grace: Duration
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void
    /// Ends the grace period.
    @ObservationIgnored private var graceTask: Task<Void, Never>?

    /// - Parameters:
    ///   - grace: how long the presentation still counts as shown without a screen, so moving it
    ///     to another display or a short dropout of AirPlay does not end it.
    ///   - sleep: waits; tests pass a fake one.
    public init(grace: Duration = .zero, sleep: (@MainActor (Duration) async throws -> Void)? = nil) {
        self.grace = grace
        // Not a default argument: Swift 6.3 can crash on an async closure there (architecture.md).
        self.sleep = sleep ?? { try await Task.sleep(for: $0) }
    }

    isolated deinit {
        graceTask?.cancel()
    }

    public func show(_ id: String) {
        graceTask?.cancel()
        graceTask = nil
        shown.insert(id)
        if !isShowing { isShowing = true }
    }

    public func hide(_ id: String) {
        guard shown.remove(id) != nil, shown.isEmpty else { return }
        guard grace > .zero else {
            isShowing = false
            return
        }
        graceTask = Task { [weak self, grace, sleep] in
            try? await sleep(grace)
            guard !Task.isCancelled else { return }
            self?.isShowing = false
        }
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
