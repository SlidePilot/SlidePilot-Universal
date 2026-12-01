import SlidePilotCore
import SwiftUI

/// Covers the whole presentation with the time left of a break (CUR-04). Part of the slide
/// surface, so the colors and the size, fitted to the screen, are the content, not UI. Only
/// digits: they need no translation for the audience.
struct BreakCover: View {
    let countdown: BreakCountdown?

    var body: some View {
        if let countdown {
            GeometryReader { geometry in
                BreakTime(countdown: countdown)
                    .font(.system(size: fontSize(for: countdown, in: geometry.size), weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(.black)
        }
    }

    /// Sized for the break's whole length, so the digits keep their size while it runs.
    private func fontSize(for countdown: BreakCountdown, in size: CGSize) -> CGFloat {
        let characters = CGFloat(BreakCountdown.text(seconds: countdown.duration).count)
        // A digit is about 0.65 times as wide as the font is high.
        return max(1, min(size.width * 0.85 / (characters * 0.65), size.height * 0.6))
    }
}

/// The time left, updated every second until 0:00. Used by the audience and the presenter.
struct BreakTime: View {
    let countdown: BreakCountdown

    var body: some View {
        if countdown.hasFinished {
            text(seconds: 0)
        } else {
            // Refreshes exactly when the value changes.
            TimelineView(.periodic(from: countdown.start, by: 1)) { context in
                text(seconds: countdown.remainingSeconds(at: context.date))
            }
        }
    }

    private func text(seconds: Int) -> some View {
        Text(verbatim: BreakCountdown.text(seconds: seconds))
            .monospacedDigit()
            .accessibilityLabel(Text("Break"))
            // Spoken as words, not as digits with colons.
            .accessibilityValue(Text(
                Duration.seconds(seconds),
                format: .units(allowed: [.hours, .minutes, .seconds], width: .wide)
            ))
    }
}
