import SlidePilotCore
import SwiftUI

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
        content
            // The command rules turn the commands off while one of its sheets is open.
            .timeControls(session, isSettingTimer: $isSettingTimer)
            .presenterBreak(session)
    }
}

/// The Time item of the presenter's and the remote's toolbar (#189, TIME-09) in the style and
/// place the toolbar rules give: the Mac's split button, the regular bar's two items in one
/// glass capsule, or the compact bar's Time menu.
struct TimeToolbarItems: ToolbarContent {
    let controller: any TimeControlling
    @Binding var isSettingTimer: Bool
    let rules: ToolbarRules

    var body: some ToolbarContent {
        switch rules.timeStyle {
        case .split:
            ToolbarItem(placement: rules.placement(.time)) {
                TimeToolbarMenu(controller: controller, isSettingTimer: $isSettingTimer, style: .split)
            }
        case .pair:
            // Two items in one glass capsule, like the Mac's split button (#189).
            ToolbarItem(placement: rules.placement(.time)) {
                TimeStartStopButton(controller: controller)
            }
            ToolbarItem(placement: rules.placement(.time)) {
                TimeToolbarMenu(controller: controller, isSettingTimer: $isSettingTimer, style: .options)
            }
        case .menu:
            ToolbarItem(placement: rules.placement(.time)) {
                TimeToolbarMenu(controller: controller, isSettingTimer: $isSettingTimer, style: .compact)
            }
        }
    }
}

/// The Time controls in the presenter's toolbar (TIME-02 to TIME-04): a click or tap starts or stops the time, a menu resets it and sets or
/// turns off the timer. The clock above the slides shows whether the timer is on. The
/// remote shows the same (TIME-09), without the break.
///
/// - Mac: one split button, Start/Stop on the left, the menu behind the chevron.
/// - iPad: the same as two buttons, `TimeStartStopButton` and this menu with the chevron, since
///   a long press is hard to discover (same decision).
/// - A compact bar (iPhone in portrait, a narrow iPad window): a plain Time menu with Start/Stop as its
///   first item, the same in the bar and in the overflow menu, which drops a primary action.
struct TimeToolbarMenu: View {
    enum Style {
        /// Start/Stop as the primary action (Mac).
        case split
        /// Only the menu, behind a chevron, next to `TimeStartStopButton` (iPad).
        case options
        /// A Time menu with Start/Stop as its first item (compact bar).
        case compact
    }

    let controller: any TimeControlling
    @Binding var isSettingTimer: Bool
    let style: Style
    /// The length of the next break (CUR-04), read here for the menu's identity.
    @AppStorage(BreakCountdown.durationKey) private var breakSeconds = BreakCountdown.defaultSeconds

    var body: some View {
        let timer = controller.presentationTimer
        let isRunning = timer?.isRunning ?? false
        // Read here, not in the menu's content: the system builds the content outside the
        // body's observation, so a timer set later left Turn Off Timer disabled (iOS).
        let hasTimer = timer?.mode == .timer
        let hasBreak = controller.breakSession?.breakCountdown != nil
        // With an end time Start/Stop is off, and Reset Time until it has passed (TIME-10).
        let canToggle = controller.canToggleTime
        let canReset = controller.canResetTime
        // A split button cannot turn off its click alone, so while Start/Stop is off the Mac
        // shows the plain Time menu of the compact bar, with Start/Stop as a disabled item.
        let style = style == .split && !canToggle ? Style.compact : style
        Group {
            switch style {
            case .split:
                Menu {
                    items(style, isRunning: isRunning, hasTimer: hasTimer, hasBreak: hasBreak, canToggle: canToggle, canReset: canReset)
                } label: {
                    TimeStartStopButton.label(isRunning: isRunning)
                } primaryAction: {
                    controller.toggleTime()
                }
                .help(TimeStartStopButton.help(isRunning: isRunning))
            case .options:
                Menu {
                    items(style, isRunning: isRunning, hasTimer: hasTimer, hasBreak: hasBreak, canToggle: canToggle, canReset: canReset)
                } label: {
                    // The chevron of the Mac's split button; VoiceOver reads "Time".
                    Label("Time", systemImage: "chevron.down")
                }
                .help(Text("Time"))
            case .compact:
                Menu {
                    items(style, isRunning: isRunning, hasTimer: hasTimer, hasBreak: hasBreak, canToggle: canToggle, canReset: canReset)
                } label: {
                    Label("Time", systemImage: "stopwatch")
                }
                .help(Text("Time"))
            }
        }
        // Rebuilt when the timer is set or turned off, Start/Stop or Reset Time turn on or
        // off, a break starts or ends, or the break length changes.
        .toolbarMenuIdentity([hasTimer ? 1 : 0, hasBreak ? 1 : 0, breakSeconds, canToggle ? 1 : 0, canReset ? 1 : 0])
    }

    @ViewBuilder private func items(
        _ style: Style, isRunning: Bool, hasTimer: Bool, hasBreak: Bool, canToggle: Bool, canReset: Bool
    ) -> some View {
        if style == .compact {
            Button {
                controller.toggleTime()
            } label: {
                TimeStartStopButton.label(isRunning: isRunning)
            }
            .disabled(!canToggle)
            Divider()
        }
        Button("Reset Time", systemImage: "arrow.counterclockwise") {
            controller.resetTime()
        }
        .disabled(!canReset)
        Divider()
        // Also changes a running timer without switching it off (TIME-04).
        Button("Set Timer…", systemImage: "timer") {
            isSettingTimer = true
        }
        Button("Turn Off Timer", systemImage: "stopwatch") {
            controller.turnOffTimer()
        }
        .disabled(!hasTimer)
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
        // Nothing to pause while the timer counts down to an end time (TIME-10).
        .disabled(!controller.canToggleTime)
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

/// Back to the stopwatch (TIME-04, changed), in the Tools menu.
struct TurnOffTimerButton: View {
    let controller: any TimeControlling

    var body: some View {
        Button("Turn Off Timer") {
            controller.turnOffTimer()
        }
        .disabled(controller.presentationTimer?.mode != .timer)
    }
}
