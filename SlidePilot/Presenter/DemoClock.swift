#if DEBUG
import Foundation
import SlidePilotCore

/// Debug and test builds only: fixes the presenter clock for App Store captures (STORE-02),
/// so raw captures need no code changes. Set at launch with `-SlidePilotDemoClock 9:41`
/// (`H:MM` or `H:MM:SS`, 24-hour), or at build time with
/// `SLIDEPILOT_DEBUG_FLAGS=SLIDEPILOT_DEMO_CLOCK` for 9:41, since the Mac test host starts
/// the app without custom arguments.
enum DemoClock {
    /// The fixed clock date (today at that time), or nil for the live clock.
    static let fixedDate: Date? = time.flatMap { $0.date(on: .now, calendar: .current) }

    private static var time: FixedClockTime? {
        if let text = UserDefaults.standard.string(forKey: "SlidePilotDemoClock") {
            return FixedClockTime(text)
        }
        #if SLIDEPILOT_DEMO_CLOCK
        return .storeDefault
        #else
        return nil
        #endif
    }
}
#endif
