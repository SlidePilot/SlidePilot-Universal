import Foundation

/// A fixed time of day for the presenter clock, so App Store captures show the same time
/// (9:41) on every run (STORE-02). The app reads it only in debug and test builds.
public struct FixedClockTime: Sendable, Equatable {
    public var hour: Int
    public var minute: Int
    public var second: Int

    /// The time Apple uses in its product images.
    public static let storeDefault = FixedClockTime(hour: 9, minute: 41, second: 0)

    public init(hour: Int, minute: Int, second: Int = 0) {
        self.hour = hour
        self.minute = minute
        self.second = second
    }

    /// Reads `H:MM` or `H:MM:SS` on a 24-hour clock, e.g. `9:41` or `14:05:30`.
    public init?(_ text: String) {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.count <= 2 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              parts.dropFirst().allSatisfy({ $0.count == 2 }) else { return nil }
        let values = parts.compactMap { Int($0) }
        guard values.count == parts.count, (0...23).contains(values[0]), (0...59).contains(values[1]) else { return nil }
        let second = values.count == 3 ? values[2] : 0
        guard (0...59).contains(second) else { return nil }
        self.init(hour: values[0], minute: values[1], second: second)
    }

    /// This time on the calendar day of `day`.
    public func date(on day: Date, calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: hour, minute: minute, second: second, of: day)
    }
}
