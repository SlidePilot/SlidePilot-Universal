import SlidePilotCore
import SwiftUI

/// Covers the whole presentation with the time left of a break and, below it, when the break
/// ends (CUR-04). Part of the slide surface, so the colors and the size, fitted to the screen,
/// are the content, not UI. The end time is in the system's language and time format.
struct BreakCover: View {
    let countdown: BreakCountdown?

    var body: some View {
        if let countdown {
            GeometryReader { geometry in
                let fontSize = fontSize(for: countdown, in: geometry.size)
                VStack(spacing: fontSize * 0.1) {
                    BreakTime(countdown: countdown)
                        .font(.system(size: fontSize, weight: .semibold))
                    BreakEndTime(countdown: countdown)
                        .font(.system(size: fontSize * 0.25))
                        .foregroundStyle(.white.opacity(0.75))
                }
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

/// "Back at 14:30" below the countdown (CUR-04). Follows Add 1 Minute and is gone at 0:00.
private struct BreakEndTime: View {
    let countdown: BreakCountdown

    var body: some View {
        if !countdown.hasFinished {
            // Ticks with the countdown, so the line goes at 0:00 with it.
            TimelineView(.periodic(from: countdown.start, by: 1)) { context in
                if let end = countdown.endTime(at: context.date) {
                    Text("Back at \(BreakCountdown.endText(end))", comment: "Break screen: when the break ends, e.g. “Back at 14:30”.")
                }
            }
        }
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
