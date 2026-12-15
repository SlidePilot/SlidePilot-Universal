import Observation

/// Which trial start offers this launch has shown (PRO-03, PRO-04, ADR 0020).
///
/// The purchase offer at the start of a trial shows at most once per app launch for each
/// limited feature. Rehearsing, starting the presentation again or opening remote mode again
/// shows no further start offer: the presenter's trial hint and the audience banner already
/// say it is a trial. The offer at the end of a trial is not limited by this.
///
/// The app owns one instance per launch for each place that offers a trial start and shares
/// it between that place's sessions.
@MainActor
@Observable
public final class TrialStartOffers {
    private var offered: Set<LimitedFeature> = []

    public init() {}

    /// Whether the start offer of `feature` may still show in this launch.
    public func isDue(_ feature: LimitedFeature) -> Bool {
        !offered.contains(feature)
    }

    /// Records that the start offer of `feature`, or its end offer, which also says it is a
    /// trial, was shown.
    public func markShown(_ feature: LimitedFeature) {
        offered.insert(feature)
    }
}
