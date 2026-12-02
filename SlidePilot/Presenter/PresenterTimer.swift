import SlidePilotCore
import SwiftUI

/// The timer of the focused presenter window, for the break, curtain and pointer commands.
/// The Moderator menu's time commands use `FocusedTimeControls`.
struct FocusedPresenterTimer {
    let session: PresentationSession
    /// `nil` in the Mac presentation window: the Set Timer sheet belongs to the presenter.
    let showSetTimer: (() -> Void)?
}

extension FocusedValues {
    @Entry var presenterTimer: FocusedPresenterTimer?
}

extension View {
    /// The clock and the stopwatch/timer above the slides.
    func presenterTimeDisplay(_ session: PresentationSession) -> some View {
        timeDisplay(session)
    }

    /// The Set Timer sheet and the menu commands. The toolbar's Time button opens the same
    /// sheet through `isSettingTimer` (`PresenterToolbar`). Apply it, and keep that state, on
    /// a view that stays when the presenter's bars are rebuilt (#241).
    func presenterTimerControls(_ session: PresentationSession, isSettingTimer: Binding<Bool>) -> some View {
        modifier(PresenterTimerModifier(session: session, isSettingTimer: isSettingTimer))
    }
}

private struct PresenterTimerModifier: ViewModifier {
    let session: PresentationSession
    @Binding var isSettingTimer: Bool

    func body(content: Content) -> some View {
        let isBlocked = isSettingTimer || session.isChoosingBreakDuration
        content
            .timeControls(session, isSettingTimer: $isSettingTimer, isBlocked: session.isChoosingBreakDuration)
            .focusedSceneValue(\.presenterTimer, isBlocked ? nil : FocusedPresenterTimer(
                session: session,
                showSetTimer: { isSettingTimer = true }
            ))
            .presenterBreak(session)
    }
}

/// The Time item of the presenter's and the remote's toolbar (#189, TIME-09): the Mac's split
/// button, the iPad's two items in one glass capsule, or the compact Time menu.
struct TimeToolbarItems: ToolbarContent {
    let controller: any TimeControlling
    @Binding var isSettingTimer: Bool
    let focus: PresenterToolbarFocus

    var body: some ToolbarContent {
        #if os(macOS)
        ToolbarItem(placement: focus.placement()) {
            TimeToolbarMenu(controller: controller, isSettingTimer: $isSettingTimer, style: .split)
        }
        #else
        if focus == .none {
            // Two items in one glass capsule, like the Mac's split button (#189).
            ToolbarItem {
                TimeStartStopButton(controller: controller)
            }
            ToolbarItem {
                TimeToolbarMenu(controller: controller, isSettingTimer: $isSettingTimer, style: .options)
            }
        } else {
            ToolbarItem(placement: focus.placement()) {
                TimeToolbarMenu(controller: controller, isSettingTimer: $isSettingTimer, style: .compact)
            }
        }
        #endif
    }
}

/// The Time controls in the presenter's toolbar (TIME-02 to TIME-04; product-owner decision
/// 2026-11-25, #189): a click or tap starts or stops the time, a menu resets it and sets or
/// turns off the timer. The clock above the slides shows whether the timer is on. The
/// remote shows the same (TIME-09), without the break.
///
/// - Mac: one split button, Start/Stop on the left, the menu behind the chevron.
/// - iPad: the same as two buttons, `TimeStartStopButton` and this menu with the chevron, since
///   a long press is hard to discover (same decision).
/// - Compact sizes (iPhone, a narrow iPad window): a plain Time menu with Start/Stop as its
///   first item, the same in the bar and in the overflow menu, which drops a primary action.
struct TimeToolbarMenu: View {
    enum Style {
        /// Start/Stop as the primary action (Mac).
        case split
        /// Only the menu, behind a chevron, next to `TimeStartStopButton` (iPad).
        case options
        /// A Time menu with Start/Stop as its first item (compact sizes).
        case compact
    }

    let controller: any TimeControlling
    @Binding var isSettingTimer: Bool
    let style: Style
    /// The length of the next break (CUR-04), read here for the menu's identity.
    @AppStorage(BreakCountdown.durationKey) private var breakSeconds = BreakCountdown.defaultSeconds
    /// Optional, so snapshots and previews without settings leave out the timer warnings.
    @Environment(AppSettings.self) private var settings: AppSettings?

    var body: some View {
        let timer = controller.presentationTimer
        let isRunning = timer?.isRunning ?? false
        // Read here, not in the menu's content: the system builds the content outside the
        // body's observation, so a timer set later left Turn Off Timer disabled (iOS).
        let hasTimer = timer?.mode == .timer
        let warnings = settings?.timerWarnings ?? .default
        let hasBreak = controller.breakSession?.breakCountdown != nil
        Group {
            switch style {
            case .split:
                Menu {
                    items(isRunning: isRunning, hasTimer: hasTimer, hasBreak: hasBreak)
                } label: {
                    TimeStartStopButton.label(isRunning: isRunning)
                } primaryAction: {
                    controller.toggleTime()
                }
                .help(TimeStartStopButton.help(isRunning: isRunning))
            case .options:
                Menu {
                    items(isRunning: isRunning, hasTimer: hasTimer, hasBreak: hasBreak)
                } label: {
                    // The chevron of the Mac's split button; VoiceOver reads "Time".
                    Label("Time", systemImage: "chevron.down")
                }
                .help(Text("Time"))
            case .compact:
                Menu {
                    items(isRunning: isRunning, hasTimer: hasTimer, hasBreak: hasBreak)
                } label: {
                    Label("Time", systemImage: "stopwatch")
                }
            }
        }
        // The Mac builds the toolbar menu once and keeps the items' state; a new identity
        // rebuilds it when the timer is set or turned off, a warning changes or a break starts
        // or ends.
        .id([hasTimer ? 1 : 0, warnings.firstMinutes, warnings.secondMinutes, hasBreak ? 1 : 0, breakSeconds])
    }

    @ViewBuilder private func items(isRunning: Bool, hasTimer: Bool, hasBreak: Bool) -> some View {
        if style == .compact {
            Button {
                controller.toggleTime()
            } label: {
                TimeStartStopButton.label(isRunning: isRunning)
            }
            Divider()
        }
        Button("Reset Time", systemImage: "arrow.counterclockwise") {
            controller.resetTime()
        }
        Divider()
        // Also changes a running timer without switching it off (TIME-04).
        Button("Set Timer…", systemImage: "timer") {
            isSettingTimer = true
        }
        Button("Turn Off Timer", systemImage: "stopwatch") {
            controller.turnOffTimer()
        }
        .disabled(!hasTimer)
        if controller.offersTimerWarnings, let settings {
            TimerWarningPickers(settings: settings)
        }
        if let session = controller.breakSession {
            Divider()
            BreakMenu(session: session, hasBreak: hasBreak, allowsCustom: true, showsSymbols: true)
        }
    }
}

/// Starts or stops the time (TIME-02), left of `TimeToolbarMenu` on the iPad.
struct TimeStartStopButton: View {
    let controller: any TimeControlling

    var body: some View {
        let isRunning = controller.presentationTimer?.isRunning ?? false
        Button {
            controller.toggleTime()
        } label: {
            Self.label(isRunning: isRunning)
        }
        .help(Self.help(isRunning: isRunning))
    }

    static func label(isRunning: Bool) -> Label<Text, Image> {
        Label(
            isRunning ? "Stop Time" : "Start Time",
            systemImage: isRunning ? "pause.fill" : "play.fill"
        )
    }

    static func help(isRunning: Bool) -> Text {
        isRunning ? Text("Stop Time") : Text("Start Time")
    }
}

/// Back to the stopwatch (TIME-04, changed), in the Moderator menu.
struct TurnOffTimerButton: View {
    let controller: any TimeControlling

    var body: some View {
        Button("Turn Off Timer") {
            controller.turnOffTimer()
        }
        .disabled(controller.presentationTimer?.mode != .timer)
    }
}
