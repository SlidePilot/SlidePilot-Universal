import SlidePilotCore
import SwiftUI

/// The focused window's part of the menu commands (#336): what the window controls and the
/// `CommandRules` of its kind and state. The presenter and the Mac presentation window
/// publish it with their keys (`presenterKeys`), the remote with its own. Every app command
/// asks it whether it is on; the window and the state are decided only there.
struct WindowCommands {
    let rules: CommandRules
    /// The presenter's or the presentation window's session; `nil` in the remote.
    var session: PresentationSession?
    /// The remote window's control; `nil` in the presenter.
    var remote: RemoteControl?
    /// The window's draw mode and its tools: of the document, or of the remote (REM-08).
    var drawing: DrawingCommands?

    func isEnabled(_ command: CommandRules.Command) -> Bool {
        rules.isEnabled(command)
    }

    /// The session if `command` is on here.
    func session(for command: CommandRules.Command) -> PresentationSession? {
        rules.isEnabled(command) ? session : nil
    }

    /// The drawing tools if `command` is on here.
    func drawing(for command: CommandRules.Command) -> DrawingCommands? {
        rules.isEnabled(command) ? drawing : nil
    }

    /// The remote if `command` is on here.
    func remote(for command: CommandRules.Command) -> RemoteControl? {
        rules.isEnabled(command) ? remote : nil
    }
}

extension FocusedValues {
    @Entry var windowCommands: WindowCommands?
}

extension View {
    /// A menu shortcut without modifiers (e.g. **O** for the navigator). The command rules
    /// turn its item off while text can be typed or a sheet is open
    /// (`CommandRules.Command.hasTextShortcut`).
    func plainKeyShortcut(_ key: KeyEquivalent) -> some View {
        keyboardShortcut(key, modifiers: [])
    }
}
