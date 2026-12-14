import Foundation
import SlidePilotCore
import Testing

@Suite("Fixed clock time for store captures (STORE-02)")
struct FixedClockTimeTests {
    @Test("Reads hours and minutes, with optional seconds", arguments: [
        ("9:41", FixedClockTime(hour: 9, minute: 41)),
        ("09:41", FixedClockTime(hour: 9, minute: 41)),
        ("14:05:30", FixedClockTime(hour: 14, minute: 5, second: 30)),
        (" 0:00 ", FixedClockTime(hour: 0, minute: 0)),
        ("23:59:59", FixedClockTime(hour: 23, minute: 59, second: 59)),
    ])
    func parses(text: String, expected: FixedClockTime) {
        #expect(FixedClockTime(text) == expected)
    }

    @Test("Rejects anything that is not a time of day", arguments: [
        "", "9", "941", "9:4", "9:410", "24:00", "9:60", "9:41:60", "9:41:", ":41", "-1:30", "9:41 AM", "٩:٤١", "9:41:00:00",
    ])
    func rejects(text: String) {
        #expect(FixedClockTime(text) == nil)
    }

    @Test("The store default is 9:41")
    func storeDefault() {
        #expect(FixedClockTime.storeDefault == FixedClockTime(hour: 9, minute: 41, second: 0))
    }

    @Test("Puts the time on the given day in the calendar's time zone")
    func dateOnDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let day = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 23, minute: 30)))
        let date = try #require(FixedClockTime(hour: 9, minute: 41).date(on: day, calendar: calendar))
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        #expect(parts == DateComponents(year: 2026, month: 12, day: 14, hour: 9, minute: 41, second: 0))
    }
}
