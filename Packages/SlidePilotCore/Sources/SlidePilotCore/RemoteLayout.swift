import Foundation

extension PresenterLayout {
    /// The remote's layout before it had one (REM-07): current and next slide.
    public static let remoteDefault = PresenterLayout.default

    /// The remote's layout for a value of the old `remoteControlLayout` setting, which only
    /// knew three fixed layouts; `nil` for an unknown value.
    public init?(legacyRemoteControlLayout rawValue: String) {
        switch rawValue {
        case "currentAndNext": self.init(arrangement: .double, slots: [.current, .next, .notes])
        case "currentAndNotes": self.init(arrangement: .double, slots: [.current, .notes, .next])
        case "current": self.init(arrangement: .single, slots: [.current, .next, .notes])
        default: return nil
        }
    }
}
