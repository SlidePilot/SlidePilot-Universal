import SlidePilotCore
import SwiftUI

extension View {
    /// Tells that notes or drawings cannot be saved (NOTES-16), through the window's queue. Every
    /// document window shows it, so it is never only behind another one; OK closes it in all.
    func saveProblemAlert() -> some View {
        modifier(SaveProblemAlert())
    }

    /// The alert for `problem`; `nil` shows none.
    func saveProblemAlert(_ problem: CompanionSaveProblem?, acknowledge: @escaping () -> Void) -> some View {
        queuedPresentation(Binding(get: { problem != nil }, set: { _ in })) { view, isPresented in
            view.alert(Text(SaveProblemText.title), isPresented: isPresented, presenting: problem) { _ in
                Button("OK", action: acknowledge)
            } message: { problem in
                Text(SaveProblemText.message(for: problem))
            }
        }
    }
}

private struct SaveProblemAlert: ViewModifier {
    /// Both missing in snapshots and previews, which then show nothing.
    @Environment(OpenCompanions.self) private var companions: OpenCompanions?
    @Environment(SessionRegistry.self) private var registry: SessionRegistry?

    func body(content: Content) -> some View {
        content.saveProblemAlert(companions?.saveProblem(during: registry)) { companions?.saveNotice.acknowledge() }
    }
}

extension OpenCompanions {
    /// The problem to show now: never during the talk of any window, it waits until that ends.
    func saveProblem(during registry: SessionRegistry?) -> CompanionSaveProblem? {
        registry?.sessions.allSatisfy(\.mayAskQuestions) == false ? nil : saveNotice.shown
    }
}

/// The words of the notice and of the Mac's question at quit.
enum SaveProblemText {
    static let title = LocalizedStringResource("Your Changes Can’t Be Saved")

    static func message(for problem: CompanionSaveProblem) -> LocalizedStringResource {
        switch problem {
        case .storageFull:
            "The storage of this device is full. Your latest notes and drawings are kept only while SlidePilot is open. Free up storage, then return to SlidePilot. It saves them automatically."
        case .cannotWrite:
            "SlidePilot can’t write to the storage of this device. Your latest notes and drawings are kept only while SlidePilot is open. To keep them, export them as a SlidePilot file."
        }
    }
}

#if os(macOS)
extension SaveProblemText {
    /// Asks whether to quit although notes or drawings are then lost. AppKit's alert, as the app
    /// asks and not a window: there may be none.
    static func confirmsQuit(despite problem: CompanionSaveProblem) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Quit Without Saving Your Changes?")
        alert.informativeText = switch problem {
        case .storageFull:
            String(localized: "The storage of this device is full. If you quit now, your latest notes and drawings are lost. Free up storage to save them.")
        case .cannotWrite:
            String(localized: "SlidePilot can’t write to the storage of this device. If you quit now, your latest notes and drawings are lost. To keep them, export them as a SlidePilot file.")
        }
        // Escape cancels in every language, and Return never quits.
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: String(localized: "Quit Anyway")).hasDestructiveAction = true
        // From the run loop and not in the caller's task: a modal loop inside a main-actor job
        // blocks every other one, e.g. the commands of a remote (see RemoteFallbackAlertPresenter).
        return await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.default, .modalPanel]) {
                MainActor.assumeIsolated {
                    continuation.resume(returning: alert.runModal() == .alertSecondButtonReturn)
                }
            }
        }
    }
}
#endif
