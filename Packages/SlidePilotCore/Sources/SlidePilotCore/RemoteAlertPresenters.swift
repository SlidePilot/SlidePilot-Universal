/// Who shows the remote's pairing alerts (REM-02), so a pairing code shows exactly once.
///
/// Views that can show the alerts register while they are visible; the one that appeared
/// last shows them. While there is none (document browser, a Mac without windows), the
/// app's fallback shows them in a system alert, if it can.
public struct RemoteAlertPresenters<ID: Hashable & Sendable>: Sendable {
    public enum Presenter: Hashable, Sendable {
        /// The visible view with this ID.
        case view(ID)
        /// The system alert shown without a view.
        case fallback
    }

    /// The visible views in the order they appeared.
    public private(set) var views: [ID] = []

    public init() {}

    /// A view appeared, or came back in front of the others; it shows the alerts from now on.
    public mutating func viewAppeared(_ id: ID) {
        views.removeAll { $0 == id }
        views.append(id)
    }

    public mutating func viewWentAway(_ id: ID) {
        views.removeAll { $0 == id }
    }

    /// Who shows the alerts now; `nil` if nobody can, so a pairing request must be rejected.
    /// A view always comes before the fallback.
    public func presenter(fallbackIsAvailable: Bool) -> Presenter? {
        if let view = views.last { return .view(view) }
        return fallbackIsAvailable ? .fallback : nil
    }
}
