import SlidePilotCore
import SwiftUI

/// The stopwatch/timer and the clock at the top of the presenter (TIME-01 to TIME-03,
/// TIME-06). Plain system text with monospaced digits instead of the old custom time view
/// (ADR 0010).
struct TimeDisplay: View {
    let timer: PresentationTimer
    let size: TimeDisplaySize
    /// When the timer turns to its warning colors (TIME-08).
    var warnings = TimerWarningThresholds.default

    // TIME-06: 70 pt (normal) and 55 pt (small) presenter time, readable from a
    // step away. Scaled with Dynamic Type relative to the largest text style.
    @ScaledMetric(relativeTo: .largeTitle) private var normalFontSize: CGFloat = 70
    @ScaledMetric(relativeTo: .largeTitle) private var smallFontSize: CGFloat = 55
    @Environment(\.isCompactHeight) private var isCompactHeight

    private var fontSize: CGFloat {
        let size = size == .small ? smallFontSize : normalFontSize
        // In compact height (e.g. a phone in landscape) the full size would take about a
        // third of the screen from the slides.
        return isCompactHeight ? size / 2 : size
    }

    var body: some View {
        // Two equal halves, the timer centered in the left one and the
        // clock in the right one, so neither moves when the other's width changes. The
        // padding keeps a gap between them when narrow windows shrink both to their halves.
        HStack(spacing: 0) {
            timerValue.padding(.horizontal).frame(maxWidth: .infinity)
            clock.padding(.horizontal).frame(maxWidth: .infinity)
        }
        .font(.system(size: fontSize, weight: .light))
        .monospacedDigit()
        .lineLimit(1)
        // Shrinks instead of truncating in narrow windows and at large text sizes.
        .minimumScaleFactor(0.3)
    }

    /// TIME-01: the wall clock with seconds in the user's locale (12 or 24 h).
    @ViewBuilder private var clock: some View {
        #if DEBUG
        if let date = DemoClock.fixedDate {
            clockText(date)
        } else {
            liveClock
        }
        #else
        liveClock
        #endif
    }

    private var liveClock: some View {
        // Refreshes on every whole wall-clock second.
        TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 1)) { context in
            clockText(context.date)
        }
    }

    private func clockText(_ date: Date) -> some View {
        let time = Text(date, format: .dateTime.hour().minute().second())
        return time
            .accessibilityLabel(Text("Clock"))
            .accessibilityValue(time)
    }

    @ViewBuilder private var timerValue: some View {
        if let anchor = timer.tickAnchor {
            TimelineView(.periodic(from: anchor, by: 1)) { context in
                TimerValueText(timer: timer, warnings: warnings, now: context.date)
            }
        } else {
            // Stopped: the value does not depend on the time.
            TimerValueText(timer: timer, warnings: warnings, now: .now)
        }
    }
}

extension EnvironmentValues {
    /// Whether the window has a compact height, like a phone in landscape. Never on the Mac,
    /// which has no size classes.
    var isCompactHeight: Bool {
        #if os(iOS)
        verticalSizeClass == .compact
        #else
        false
        #endif
    }
}

/// The stopwatch or timer value, `- HH:MM:SS` in system red in overtime (TIME-03), in the
/// warning colors as the timer's end comes closer (TIME-08).
private struct TimerValueText: View {
    let timer: PresentationTimer
    let warnings: TimerWarningThresholds
    let now: Date
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiatesWithoutColor

    var body: some View {
        let seconds = timer.displayedSeconds(at: now)
        let stage = timer.stage(at: now, thresholds: warnings)
        // Overtime has its minus sign; the two warnings get a mark, so they are not told
        // apart by color alone (WCAG 1.4.1).
        let value = Text(verbatim: TimerValueFormat.string(seconds: seconds))
        // The mark is part of the text, so it shrinks with the digits in narrow windows. The
        // label and value below replace its spoken name.
        let marked = if differentiatesWithoutColor, let symbol = stage.symbolName {
            Text("\(Image(systemName: symbol)) \(value)")
        } else {
            value
        }
        marked
            .accessibilityLabel(timer.mode == .stopwatch ? Text("Stopwatch") : Text("Timer"))
            .accessibilityValue(accessibilityValue(seconds: seconds, stage: stage))
            .foregroundStyle(stage.style)
            // The color change is not the only cue: VoiceOver says when a warning starts,
            // with high priority so it is not dropped while VoiceOver reads the notes.
            .onChange(of: stage) { _, newStage in
                guard timer.isRunning, let text = newStage.announcement else { return }
                var announcement = AttributedString(text)
                announcement.accessibilitySpeechAnnouncementPriority = .high
                AccessibilityNotification.Announcement(announcement).post()
            }
    }

    /// Spoken as words ("1 minute, 5 seconds"), not as digits with colons. The warning
    /// stage is said too, so it is not shown by color alone.
    private func accessibilityValue(seconds: Int, stage: TimerStage) -> String {
        let duration = Duration.seconds(abs(seconds))
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
        let value = switch stage {
        case .normal: duration
        case .firstWarning: String(localized: "\(duration), first warning")
        case .secondWarning: String(localized: "\(duration), second warning")
        case .overtime: String(localized: "Overtime \(duration)")
        }
        return timer.isRunning ? value : String(localized: "\(value), stopped")
    }
}

private extension TimerStage {
    /// Orange, then purple, so the second warning stays apart from the overtime red. The
    /// orange is an asset color: system orange has too little contrast on a light background.
    var style: AnyShapeStyle {
        switch self {
        case .normal: AnyShapeStyle(.primary)
        case .firstWarning: AnyShapeStyle(Color(.timerFirstWarning))
        case .secondWarning: AnyShapeStyle(.purple)
        case .overtime: AnyShapeStyle(.red)
        }
    }

    /// The mark shown with Differentiate Without Color: one exclamation mark for the first
    /// warning, two for the second.
    var symbolName: String? {
        switch self {
        case .firstWarning: "exclamationmark"
        case .secondWarning: "exclamationmark.2"
        case .normal, .overtime: nil
        }
    }

    /// What VoiceOver says when the stage starts.
    var announcement: String? {
        switch self {
        case .normal: nil
        case .firstWarning: String(localized: "First warning")
        case .secondWarning: String(localized: "Second warning")
        case .overtime: String(localized: "Overtime")
        }
    }
}
