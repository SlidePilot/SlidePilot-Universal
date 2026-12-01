import SlidePilotCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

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

/// Space, Return and Escape end a break (CUR-04); without one they stay unhandled (NAV-01).
enum BreakEndKeys {
    static let keys: Set<KeyEquivalent> = [.space, .return, .escape]

    #if os(macOS)
    /// Plain keys only, for `WindowKeyboardAnchor`.
    static func matches(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        return modifiers.isEmpty && [" ", "\r", "\u{1b}"].contains(event.charactersIgnoringModifiers)
    }
    #endif
}

extension View {
    /// The keys that end a break. Must wrap `slideNavigationKeys(_:)`, which holds the
    /// keyboard focus.
    func breakEndKeys(_ session: PresentationSession) -> some View {
        onKeyPress(keys: BreakEndKeys.keys, phases: .down) { press in
            // Typed into the notes while they are edited (NOTES-04).
            guard press.modifiers.isEmpty, !session.notes.isEditing else { return .ignored }
            return session.endBreak() ? .handled : .ignored
        }
    }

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
            .sheet(isPresented: $session.isChoosingBreakDuration) {
                SetTimerSheet(duration: seconds, title: "Break", confirmTitle: "Start", allowsZero: false) { newSeconds in
                    seconds = newSeconds
                    session.startBreak(seconds: newSeconds)
                }
            }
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
/// curtain's warning is.
struct BreakStatus: View {
    static let symbol = "cup.and.saucer"

    let session: PresentationSession
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        if let countdown = session.breakCountdown {
            if isCompact {
                // No room for a button in a compact bar: a tap on the time offers it.
                Menu {
                    Button("End Break") { session.endBreak() }
                    Button("Add 1 Minute") { session.breakCountdown?.addMinute() }
                } label: {
                    BreakTime(countdown: countdown)
                        .fixedSize()
                }
            } else {
                HStack {
                    // Only the icon is orange: orange text is too faint in light mode.
                    Image(systemName: Self.symbol)
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    BreakTime(countdown: countdown)
                    Button("End Break") { session.endBreak() }
                        .help(Text("End the break and show the slide"))
                }
                .fixedSize()
            }
        }
    }

    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }
}
