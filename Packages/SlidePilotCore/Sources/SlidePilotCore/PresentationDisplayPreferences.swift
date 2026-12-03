import Foundation

/// The display the presenter chose for the presentation, remembered per set of connected
/// displays (DOC-12, product-owner decision 2026-12-03). With the same displays connected
/// again, the presentation starts there; another set of displays uses the default rule.
///
/// Displays are identified by stable strings (the Mac's display UUIDs), which stay the same
/// across restarts, unlike the IDs of the window server. Stored only on this device.
public struct PresentationDisplayPreferences: Sendable, Equatable {
    /// The user-defaults key of the stored choices.
    public static let key = "presentationDisplays"
    /// Old sets beyond this many are dropped, so the stored value cannot grow without end.
    public static let maximumCount = 20

    /// The chosen display for each set of displays, keyed by `setKey(_:)`, and the order in
    /// which they were chosen (oldest first).
    public private(set) var choices: [String: String]
    private var order: [String]

    public init(choices: [String: String] = [:]) {
        self.choices = choices
        order = choices.keys.sorted()
    }

    /// The stored form: one dictionary, as user defaults keep it.
    public init(storedValue: Any?) {
        self.init(choices: storedValue as? [String: String] ?? [:])
    }

    public var storedValue: [String: String] { choices }

    /// The key of a set of displays: independent of their order on screen.
    public static func setKey(_ displays: [String]) -> String {
        Set(displays).sorted().joined(separator: ",")
    }

    /// The display chosen for exactly these displays, if it is still connected.
    public func preferredDisplay(among displays: [String]) -> String? {
        guard let display = choices[Self.setKey(displays)], displays.contains(display) else { return nil }
        return display
    }

    /// Remembers `display` for these displays. A single display needs no choice.
    public mutating func remember(_ display: String, among displays: [String]) {
        guard Set(displays).count >= 2, displays.contains(display) else { return }
        let key = Self.setKey(displays)
        choices[key] = display
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > Self.maximumCount {
            choices[order.removeFirst()] = nil
        }
    }
}
