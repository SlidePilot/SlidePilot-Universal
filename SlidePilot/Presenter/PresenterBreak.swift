import SlidePilotCore
import SwiftUI

extension PresentationSession {
    /// Shows a break of `seconds` to the audience instead of a curtain or a running break
    /// (CUR-04).
    func startBreak(seconds: Int) {
        breakCountdown = BreakCountdown(seconds: seconds)
    }

    /// Ends the break and shows the slide; returns whether there was one.
    @discardableResult func endBreak() -> Bool {
        // Checked first, so observers of the curtain see no change without a break.
        guard breakCountdown != nil else { return false }
        return curtainState.endBreak()
    }

    /// At 0:00 a slide change only ends the break, so a clicker alone can go on (CUR-04).
    /// Before 0:00 it changes the hidden slide, as under a curtain.
    func endFinishedBreak() -> Bool {
        guard breakCountdown != nil else { return false }
        return curtainState.endFinishedBreak()
    }
}

extension View {
    /// The sheet for a custom break, its end and what VoiceOver says. Apply it on a view that
    /// stays while the document is open.
    func presenterBreak(_ session: PresentationSession) -> some View {
        modifier(PresenterBreak(session: session))
    }
}

private struct PresenterBreak: ViewModifier {
    @Bindable var session: PresentationSession
    @AppStorage(BreakCountdown.durationKey) private var seconds = BreakCountdown.defaultSeconds

    func body(content: Content) -> some View {
        content
            .queuedPresentation($session.isChoosingBreakDuration) { view, isPresented in
                view.sheet(isPresented: isPresented) {
                    SetTimerSheet(duration: seconds, title: "Break", confirmTitle: "Start", allowsZero: false) { newSeconds in
                        seconds = newSeconds
                        session.startBreak(seconds: newSeconds)
                    }
                }
            }
            // What VoiceOver says when the freeze begins and ends; the same place as the break's.
            .freezeAnnouncements(session)
            // Notices 0:00 by the wall clock, also after sleep or a clock change.
            .task(id: session.breakCountdown) {
                while !Task.isCancelled, let countdown = session.breakCountdown, !countdown.hasFinished {
                    // Written only at the end, so nothing updates twice a second.
                    if countdown.isFinished(at: .now) { session.breakCountdown?.update() }
                    try? await Task.sleep(for: .seconds(0.5))
                }
            }
            .onChange(of: session.breakCountdown) { old, new in
                guard let text = Self.announcement(from: old, to: new) else { return }
                var announcement = AttributedString(text)
                announcement.accessibilitySpeechAnnouncementPriority = .high
                AccessibilityNotification.Announcement(announcement).post()
            }
    }

    /// The start, 0:00 and the end, not every second.
    private static func announcement(from old: BreakCountdown?, to new: BreakCountdown?) -> String? {
        guard let new else { return String(localized: "Break ended") }
        if new.hasFinished { return String(localized: "The break time is over") }
        // Adding a minute keeps the start.
        guard new.start != old?.start else { return nil }
        let duration = Duration.seconds(new.duration)
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
        return String(localized: "Break started, \(duration)")
    }
}

/// Tells the presenter how much of the break is left and ends it (CUR-04), where the
/// curtain's warning is. A compact bar has no room for a button: the time is a menu there.
struct BreakToolbarItems: ToolbarContent {
    static let symbol = "cup.and.saucer"

    let session: PresentationSession
    let isCompact: Bool

    var body: some ToolbarContent {
        if let countdown = session.breakCountdown {
            if isCompact {
                ToolbarItem(placement: HiddenScreenWarning.placement) {
                    Menu {
                        Button("End Break") { session.endBreak() }
                        Button("Add 1 Minute") { session.breakCountdown?.addMinute() }
                    } label: {
                        HStack {
                            symbol
                            BreakTime(countdown: countdown)
                        }
                        .fixedSize()
                    }
                }
            } else {
                ToolbarItem(placement: HiddenScreenWarning.placement) {
                    HStack {
                        symbol
                        BreakTime(countdown: countdown)
                    }
                    .fixedSize()
                }
                // A status, like the curtain's warning: no glass capsule around it.
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: HiddenScreenWarning.placement) {
                    Button("End Break") { session.endBreak() }
                        .help(Text("End the break and show the slide"))
                }
            }
        }
    }

    /// Only the icon is orange: orange text is too faint in light mode.
    private var symbol: some View {
        Image(systemName: Self.symbol)
            .foregroundStyle(.orange)
            .accessibilityHidden(true)
    }
}
