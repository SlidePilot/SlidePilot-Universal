import SlidePilotCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

extension View {
    /// On iPhone, a burst of strong taps when the running timer reaches the first warning, the
    /// second warning and the end of the time (TIME-08, #299), in the presenter and the remote. No
    /// sound, no own setting: the system turns it off with System Haptics. Independent of the
    /// time display, so it also works while the display is hidden or makes room for drawing.
    /// Nothing on iPad and Mac.
    func timerWarningHaptics(timer: PresentationTimer?, warnings: TimerWarningThresholds) -> some View {
        #if os(iOS)
        background {
            if UIDevice.current.userInterfaceIdiom == .phone, let timer, timer.mode == .timer {
                TimerWarningHapticsWatcher(timer: timer, warnings: warnings)
            }
        }
        #else
        self
        #endif
    }
}

#if os(iOS)
/// Follows the timer's stage second by second; `TimerWarningSignal` (Core) decides when a
/// stage signals.
private struct TimerWarningHapticsWatcher: View {
    let timer: PresentationTimer
    let warnings: TimerWarningThresholds
    /// Created with the first stage seen, which signals nothing.
    @State private var signal: TimerWarningSignal?
    /// Counts the pulses of a burst; each change is one strong tap.
    @State private var pulse = 0

    var body: some View {
        Group {
            if let anchor = timer.tickAnchor {
                TimelineView(.periodic(from: anchor, by: 1)) { context in
                    observer(stage: timer.stage(at: context.date, thresholds: warnings))
                }
            } else {
                observer(stage: timer.stage(at: .now, thresholds: warnings))
            }
        }
        // A single tap is easy to miss while talking, so each signal is a burst of strong
        // taps, longer as the end comes closer (#299). The count changes with every signal,
        // also for the same stage after a reset; a newer signal cancels a running burst.
        .task(id: signal?.signalCount ?? 0) {
            guard let stage = signal?.lastSignal, signal?.signalCount ?? 0 > 0 else { return }
            for index in 0..<stage.signalPulses {
                if index > 0 {
                    do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
                }
                pulse += 1
            }
        }
        .sensoryFeedback(.impact(weight: .heavy, intensity: 1), trigger: pulse)
        .accessibilityHidden(true)
    }

    private func observer(stage: TimerStage) -> some View {
        Color.clear
            .onAppear { take(stage) }
            .onChange(of: stage) { _, newStage in take(newStage) }
    }

    private func take(_ stage: TimerStage) {
        if signal == nil {
            signal = TimerWarningSignal(stage: stage)
        } else {
            signal?.update(stage: stage, isRunning: timer.isRunning)
        }
    }
}
#endif
