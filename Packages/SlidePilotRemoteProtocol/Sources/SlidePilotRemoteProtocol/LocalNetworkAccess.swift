/// What a browser or listener found out about the app's local network access (REM-02).
public enum LocalNetworkAccess: Sendable {
    case working
    /// The user declined the system's permission or turned it off.
    case denied
}

/// Whether to tell the user that the system keeps the app off the local network (REM-02),
/// from the reports of the app's browser and listener.
///
/// A denial counts at once. A browser or listener can report that it works just before the
/// system denies it, on every attempt, so "working" only counts once the caller confirms it
/// a moment later and no other report came in between.
public struct LocalNetworkAccessTracker: Sendable {
    /// Stands for one "working" report that waits to be confirmed.
    public struct PendingRecovery: Sendable, Equatable {
        fileprivate let report: Int
    }

    public private(set) var isDenied: Bool
    private var reports = 0

    public init(isDenied: Bool = false) {
        self.isDenied = isDenied
    }

    /// Takes a report. Returns a recovery to confirm after a short delay when the report
    /// may end a denial.
    public mutating func report(_ access: LocalNetworkAccess) -> PendingRecovery? {
        reports += 1
        switch access {
        case .denied:
            isDenied = true
            return nil
        case .working:
            return isDenied ? PendingRecovery(report: reports) : nil
        }
    }

    /// Ends the denial, unless another report came after the one `recovery` stands for.
    public mutating func confirm(_ recovery: PendingRecovery) {
        guard recovery.report == reports else { return }
        isDenied = false
    }

    /// Nothing browses or advertises any more, so nothing is known until the next report.
    public mutating func reset() {
        reports += 1
        isDenied = false
    }
}
