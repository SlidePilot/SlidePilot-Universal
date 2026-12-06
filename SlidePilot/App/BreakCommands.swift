import SlidePilotCore
import SwiftUI

/// The Break submenu of the Presentation menu (CUR-04).
struct BreakMenuItems: View {
    @FocusedValue(\.windowCommands) private var commands

    var body: some View {
        // Off under a sheet, like the curtain (`CommandRules`).
        let session = commands?.session(for: .breakCountdown)
        BreakMenu(
            session: session,
            hasBreak: session?.breakCountdown != nil,
            // The sheet belongs to the presenter, like Set Timer….
            allowsCustom: commands?.isEnabled(.customBreak) == true,
            showsSymbols: false,
            shortcut: KeyboardShortcut("b", modifiers: [.command, .option])
        )
    }
}

/// Starts, extends and ends a break (CUR-04), in the Presentation menu and the toolbar's
/// Time menu, the only place on iPhone and iPad without a keyboard.
struct BreakMenu: View {
    let session: PresentationSession?
    /// Read by the caller: toolbar menus build their content outside the body's observation.
    let hasBreak: Bool
    let allowsCustom: Bool
    let showsSymbols: Bool
    var shortcut: KeyboardShortcut?
    @AppStorage(BreakCountdown.durationKey) private var seconds = BreakCountdown.defaultSeconds

    var body: some View {
        Menu {
            Group {
                if hasBreak {
                    Button("End Break") { session?.endBreak() }
                        .keyboardShortcut(shortcut)
                    Button("Add 1 Minute") { session?.breakCountdown?.addMinute() }
                } else {
                    let duration = Duration.seconds(seconds)
                        .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
                    Button("Start Break (\(duration))") { session?.startBreak(seconds: seconds) }
                        .keyboardShortcut(shortcut)
                }
                Divider()
                ForEach(BreakCountdown.presets, id: \.self) { preset in
                    Button {
                        seconds = preset
                        session?.startBreak(seconds: preset)
                    } label: {
                        Text(Duration.seconds(preset), format: .units(allowed: [.minutes], width: .wide))
                    }
                }
                Button("Custom…") { session?.isChoosingBreakDuration = true }
                    .disabled(!allowsCustom)
            }
            .disabled(session == nil)
        } label: {
            if showsSymbols {
                Label("Break", systemImage: BreakToolbarItems.symbol)
            } else {
                Text("Break")
            }
        }
    }
}
