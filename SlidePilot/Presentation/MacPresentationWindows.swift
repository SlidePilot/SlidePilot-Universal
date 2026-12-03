#if os(macOS)
import AppKit
import SlidePilotCore
import SwiftUI

/// Scene ID of the presentation windows; each window shows the session with the ID it opens with.
enum PresentationScene {
    static let id = "presentation"
}

/// AppKit glue for the presentation windows (DOC-04, DOC-05, DOC-06). SwiftUI on macOS 26
/// cannot choose a screen, enter full screen or keep another window key, see
/// docs/prototypes/external-display.md. All of that stays in this file.
@MainActor
@Observable
final class MacPresentationWindows {
    private struct Entry {
        weak var presenter: NSWindow?
        weak var presentation: NSWindow?
        /// The screen the presentation was opened on or last seen on.
        var screen: CGDirectDisplayID?
        var isPresenting = false
        /// Where the presenter was before the last screen change, so it can be put back.
        var presenterFrame: CGRect?
        var presenterScreen: CGDirectDisplayID?
        /// The frame of `presenterScreen` at that time, to convert `presenterFrame`.
        var presenterScreenFrame: CGRect?
        /// The connected screens at that time: moves after a screen change are macOS's, not the user's.
        var screensAtPresenterPlace: [CGDirectDisplayID] = []
        var presenterMoves: Task<Void, Never>?
        var keyChanges: Task<Void, Never>?
        /// The window is closed to open a new one on another screen; the trial goes on.
        var isReopening = false
        /// Closes the window and opens it on another screen (DOC-12, screen changes). One at a
        /// time: a new one cancels the previous one, so they never open two windows.
        var reopen: Task<Void, Never>?
    }

    /// The trial of each document's presentation window while Pro is missing (PRO-03).
    private var trials: [PresentationSession.ID: AudienceOutputTrial] = [:]
    /// The documents whose presenter is hidden behind its full-screen presentation.
    private var hiddenPresenters: Set<PresentationSession.ID> = []
    /// The documents with a presentation window, also while it is reopened on another
    /// screen, so Start and End Presentation do not flicker (DOC-05).
    private var runningPresentations: Set<PresentationSession.ID> = []
    /// The connected screens in system order, for the Presentation Display menu (DOC-12).
    private(set) var screens: [PresentationDisplay] = PresentationDisplay.connected
    /// The display chosen for each set of displays (DOC-12).
    private var displayPreferences = PresentationDisplayPreferences(
        storedValue: UserDefaults.standard.dictionary(forKey: PresentationDisplayPreferences.key)
    )

    @ObservationIgnored private var entries: [PresentationSession.ID: Entry] = [:]
    /// Each presenter's Presentation Display action, so its presentation window offers the
    /// same menu after a click into it (DOC-12).
    @ObservationIgnored var displayChoosers: [PresentationSession.ID: (CGDirectDisplayID) -> Void] = [:]
    /// Screens for the presentation windows about to open, consumed in order by their
    /// placement (several documents can open at once).
    @ObservationIgnored private var pendingScreens: [CGDirectDisplayID?] = []

    func trial(for id: PresentationSession.ID) -> AudienceOutputTrial? {
        trials[id]
    }

    /// Starts a new trial for a presentation the user starts (PRO-03, ADR 0020): every
    /// presentation window is audience output, also on a single screen.
    func startTrial(for id: PresentationSession.ID, status: ProStatus) {
        let trial = trials[id] ?? AudienceOutputTrial()
        trials[id] = trial
        trial.start(status: status)
    }

    /// Whether the presenter window cannot be seen because its presentation runs in full
    /// screen on the same screen. Sheets that must be seen wait until this is `false`.
    func isPresenterHidden(_ id: PresentationSession.ID) -> Bool {
        hiddenPresenters.contains(id)
    }

    /// Whether the presentation is (or will be) on the presenter's screen, where full screen
    /// puts it in a Space of its own.
    private func presentationHidesPresenter(_ id: PresentationSession.ID) -> Bool {
        guard let entry = entries[id] else { return false }
        return PresentationScreenPolicy.presentationHidesPresenter(
            // Where the window is now: the user may have moved its Space to another screen.
            presentationScreen: entry.presentation?.screen?.displayID ?? entry.screen,
            presenterScreen: entry.presenter?.screen?.displayID
        )
    }

    /// Follows which of the two windows has the keyboard: switching to the presenter's
    /// Space shows it again, going back to the presentation hides it.
    private func keyWindowDidChange(_ id: PresentationSession.ID) {
        guard let entry = entries[id] else { return }
        if entry.presenter?.isKeyWindow == true {
            hiddenPresenters.remove(id)
        } else if entry.presentation?.isKeyWindow == true, entry.isPresenting, presentationHidesPresenter(id) {
            hiddenPresenters.insert(id)
        }
    }

    func isPresenting(_ id: PresentationSession.ID) -> Bool {
        entries[id]?.isPresenting == true
    }

    /// Whether the document presents, for Start and End Presentation (DOC-05). Observable,
    /// and true while the window is reopened on another screen.
    func isRunning(_ id: PresentationSession.ID) -> Bool {
        runningPresentations.contains(id)
    }

    /// Closes the presentation window, also in full screen in its own Space (DOC-05). The
    /// window's `onDisappear` ends the trial like a close by the user.
    func endPresentation(_ id: PresentationSession.ID) {
        entries[id]?.reopen?.cancel()
        guard let window = entries[id]?.presentation else {
            presentationEnded(id)
            return
        }
        window.close()
    }

    /// The presentation is over: a new start is a new trial. An offer the hidden presenter
    /// could not show yet is shown now that it is back.
    private func presentationEnded(_ id: PresentationSession.ID) {
        runningPresentations.remove(id)
        hiddenPresenters.remove(id)
        trials[id]?.stop(keepingPendingOffer: true)
    }

    /// Closes the presentation window and opens it again on `screen`; `open` opens the
    /// window (SwiftUI's `openWindow`). If the presenter is given a screen, it moves there in
    /// between, so the two swap. Cancels a reopen still in progress; returns when done.
    func reopen(
        _ id: PresentationSession.ID,
        on screen: CGDirectDisplayID?,
        movingPresenterTo presenterScreen: CGDirectDisplayID? = nil,
        open: @escaping () -> Void
    ) async {
        entries[id]?.reopen?.cancel()
        let task = Task {
            guard await self.closePresentation(id) else { return }
            if let presenterScreen {
                self.movePresenter(id, to: presenterScreen)
                // The new place is the one to keep after screen changes. Not after a screen
                // change itself: macOS may just have moved the presenter.
                self.rememberPresenterPlace(id)
            }
            self.prepareToOpen(id, on: screen)
            open()
        }
        entries[id]?.reopen = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: Presentation display (DOC-12)

    /// Reads the connected screens again; call after a screen change.
    func refreshScreens() {
        let connected = PresentationDisplay.connected
        if connected != screens { screens = connected }
    }

    /// The display the presentation is on, or the one it would start on.
    func presentationScreen(for id: PresentationSession.ID) -> CGDirectDisplayID? {
        if isRunning(id), let screen = entries[id]?.presentation?.screen?.displayID ?? entries[id]?.screen {
            return screen
        }
        return startPlacement(for: id).presentation
    }

    /// Remembers `screen` for the connected set of displays and returns where the
    /// presentation and the presenter go now; `nil` when nothing has to move.
    func choose(_ screen: CGDirectDisplayID, for id: PresentationSession.ID) -> PresentationScreenPolicy.Placement<CGDirectDisplayID>? {
        let displays = PresentationDisplay.connected
        if let uuid = displays.first(where: { $0.id == screen })?.uuid {
            displayPreferences.remember(uuid, among: displays.map(\.uuid))
            UserDefaults.standard.set(displayPreferences.storedValue, forKey: PresentationDisplayPreferences.key)
        }
        // Also while the window is reopened: then `screen` is where it is about to open.
        guard isRunning(id), let entry = entries[id] else { return nil }
        let current = entry.presentation?.screen?.displayID ?? entry.screen
        guard current != screen else { return nil }
        return PresentationScreenPolicy.move(
            to: screen,
            presentationScreen: current,
            presenterScreen: entry.presenter?.screen?.displayID
        )
    }

    /// Where a new presentation goes: the chosen display for these screens, else the default.
    private func startPlacement(for id: PresentationSession.ID) -> PresentationScreenPolicy.Placement<CGDirectDisplayID> {
        let displays = PresentationDisplay.connected
        return PresentationScreenPolicy.placement(
            in: displays.map(\.id),
            presenterScreen: entries[id]?.presenter?.screen?.displayID,
            preferred: preferredScreen(among: displays)
        )
    }

    private func preferredScreen(among displays: [PresentationDisplay]) -> CGDirectDisplayID? {
        let uuid = displayPreferences.preferredDisplay(among: displays.map(\.uuid))
        return displays.first { $0.uuid == uuid }?.id
    }

    /// Moves the presenter window to `screen`, at the same place relative to the screen, so
    /// it swaps with the presentation (DOC-12).
    func movePresenter(_ id: PresentationSession.ID, to screen: CGDirectDisplayID) {
        guard let presenter = entries[id]?.presenter, let oldScreen = presenter.screen,
              oldScreen.displayID != screen,
              let target = NSScreen.screens.first(where: { $0.displayID == screen })
        else { return }
        // A full-screen presenter cannot be moved by its frame.
        if presenter.styleMask.contains(.fullScreen) { return }
        let frame = PresentationScreenPolicy.frame(presenter.frame, savedOn: oldScreen.frame, screenNowAt: target.frame)
        presenter.setFrame(presenter.constrainFrameRect(frame, to: target), display: true)
        presenter.makeKeyAndOrderFront(nil)
    }

    /// Returns `true` when the document window is seen for the first time.
    func attachPresenter(_ window: NSWindow, for id: PresentationSession.ID) -> Bool {
        let isNew = entries[id]?.presenter == nil
        entries[id, default: Entry()].presenter = window
        if isNew {
            // Both tasks end with the entry in presenterDidClose, or here when the
            // window was replaced without it.
            entries[id]?.presenterMoves?.cancel()
            entries[id]?.keyChanges?.cancel()
            let moves = NotificationCenter.default.notifications(named: NSWindow.didMoveNotification, object: window)
            entries[id]?.presenterMoves = Task { [weak self] in
                for await _ in moves {
                    self?.presenterDidMove(id)
                }
            }
            // Of any window: the presentation window is replaced on screen changes.
            let keys = NotificationCenter.default.notifications(named: NSWindow.didBecomeKeyNotification)
            entries[id]?.keyChanges = Task { [weak self] in
                for await _ in keys {
                    self?.keyWindowDidChange(id)
                }
            }
        }
        return isNew
    }

    /// Closing the document ends its presentation (DOC-04).
    func presenterDidClose(_ id: PresentationSession.ID) {
        let presentation = entries[id]?.presentation
        entries[id]?.presenterMoves?.cancel()
        entries[id]?.keyChanges?.cancel()
        entries[id]?.reopen?.cancel()
        entries[id] = nil
        displayChoosers[id] = nil
        hiddenPresenters.remove(id)
        runningPresentations.remove(id)
        trials[id]?.stop()
        trials[id] = nil
        presentation?.close()
    }

    /// Brings a running presentation to the front and keeps the presenter key. A
    /// presentation on the presenter's screen gets the keyboard itself: its Space hides
    /// the presenter. Returns `false` when no presentation window is open.
    func showRunningPresentation(_ id: PresentationSession.ID) -> Bool {
        guard let entry = entries[id], entry.isPresenting, let window = entry.presentation else { return false }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        if presentationHidesPresenter(id) {
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFront(nil)
            entry.presenter?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    /// Remembers where the presenter window is now.
    func rememberPresenterPlace(_ id: PresentationSession.ID) {
        guard let presenter = entries[id]?.presenter else { return }
        entries[id]?.presenterFrame = presenter.frame
        entries[id]?.presenterScreen = presenter.screen?.displayID
        entries[id]?.presenterScreenFrame = presenter.screen?.frame
        entries[id]?.screensAtPresenterPlace = NSScreen.screens.compactMap(\.displayID)
    }

    /// A move by the user while presenting becomes the place to return to.
    private func presenterDidMove(_ id: PresentationSession.ID) {
        guard let entry = entries[id], entry.isPresenting,
              entry.screensAtPresenterPlace == NSScreen.screens.compactMap(\.displayID)
        else { return }
        rememberPresenterPlace(id)
    }

    /// Puts the presenter window back if macOS moved it onto the presentation's screen
    /// during a screen change (hardware test M3).
    func keepPresenterInPlace(_ id: PresentationSession.ID) {
        guard let entry = entries[id], let presenter = entry.presenter, let frame = entry.presenterFrame,
              let oldScreenFrame = entry.presenterScreenFrame,
              let screen = NSScreen.screens.first(where: { $0.displayID == entry.presenterScreen })
        else { return }
        let screens = NSScreen.screens.compactMap(\.displayID)
        let current = presenter.screen?.displayID
        guard PresentationScreenPolicy.presenterShouldReturn(
            from: current,
            to: entry.presenterScreen,
            presentationScreen: entry.screen,
            screens: screens
        ) else { return }
        let restored = PresentationScreenPolicy.frame(frame, savedOn: oldScreenFrame, screenNowAt: screen.frame)
        // The screen may have a smaller resolution now.
        presenter.setFrame(presenter.constrainFrameRect(restored, to: screen), display: true)
        presenter.makeKeyAndOrderFront(nil)
    }

    /// Chooses the screen for the presentation window that opens next: `screen`, or the
    /// display chosen for these screens (DOC-12), or the default. If the chosen display holds
    /// the presenter, the presenter moves first.
    func prepareToOpen(_ id: PresentationSession.ID, on screen: CGDirectDisplayID? = nil) {
        var target = screen
        if target == nil {
            let placement = startPlacement(for: id)
            if let presenterScreen = placement.presenter {
                movePresenter(id, to: presenterScreen)
            }
            target = placement.presentation
        }
        pendingScreens.append(target)
        entries[id, default: Entry()].screen = target
        // Already now, so nothing shows on the presenter just before it is covered.
        if presentationHidesPresenter(id) {
            hiddenPresenters.insert(id)
        } else {
            hiddenPresenters.remove(id)
        }
    }

    /// Opens the presentation window directly on the chosen screen, so it never shows up
    /// on the presenter's screen first. Sized like a new presenter window, so leaving full
    /// screen gives a normal window (DOC-05). `WindowPlacement` uses top-left coordinates
    /// relative to the screen with the menu bar.
    func placement() -> WindowPlacement {
        let next = pendingScreens.isEmpty ? nil : pendingScreens.removeFirst()
        let screens = NSScreen.screens
        guard let primary = screens.first,
              let target = screens.first(where: { $0.displayID == next }) ?? screens.first
        else { return WindowPlacement() }
        let frame = PresenterWindowSize.frame(centeredIn: target.visibleFrame)
        let position = CGPoint(x: frame.minX, y: primary.frame.maxY - frame.maxY)
        return WindowPlacement(position, size: frame.size)
    }

    /// Enters full screen and gives the keyboard back to the presenter (DOC-05, DOC-06).
    /// On the presenter's screen the presentation keeps it: there the presenter is in
    /// another Space, where its keys and File > Close would act on a window nobody sees.
    func attachPresentation(_ window: NSWindow, for id: PresentationSession.ID) {
        guard entries[id]?.presentation !== window else { return }
        entries[id, default: Entry()].presentation = window
        entries[id, default: Entry()].isPresenting = true
        entries[id, default: Entry()].isReopening = false
        runningPresentations.insert(id)
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        // Deliberately unowned and short-lived: it only finishes setting up this window and
        // checks that the window is still the session's presentation before touching it.
        Task {
            // Full screen is ignored while SwiftUI is still setting up the new window.
            try? await Task.sleep(for: .milliseconds(150))
            guard let entry = self.entries[id], entry.presentation === window else { return }
            // Safety net if the placement went to another screen than chosen.
            if !window.styleMask.contains(.fullScreen), let screen = entry.screen,
               window.screen?.displayID != screen,
               let target = NSScreen.screens.first(where: { $0.displayID == screen })
            {
                window.setFrame(PresenterWindowSize.frame(centeredIn: target.visibleFrame), display: true)
            }
            if !window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
            if self.presentationHidesPresenter(id) {
                window.makeKeyAndOrderFront(nil)
            } else {
                self.entries[id]?.presenter?.makeKeyAndOrderFront(nil)
            }
        }
    }

    /// Ignores a late call from a window that was already replaced by a new one.
    func presentationDidClose(_ id: PresentationSession.ID, window: NSWindow?) {
        guard let entry = entries[id], window == nil || entry.presentation === window else { return }
        entries[id]?.presentation = nil
        entries[id]?.isPresenting = false
        // Closed by the user: the session ends; a new start is a new trial. An offer the
        // hidden presenter could not show yet is shown now that it is back.
        if !entry.isReopening {
            presentationEnded(id)
        }
    }

    /// Closes the presentation window and waits until SwiftUI has removed it, so the same
    /// session can open a new one. Returns `false` if the waiting task was cancelled.
    func closePresentation(_ id: PresentationSession.ID) async -> Bool {
        do {
            // A window that is still opening (an earlier reopen) is closed once it is there,
            // so a second `openWindow` never meets it half open.
            for _ in 0..<40 where isRunning(id) && !isPresenting(id) {
                try await Task.sleep(for: .milliseconds(50))
            }
            entries[id]?.isReopening = true
            entries[id]?.presentation?.close()
            for _ in 0..<40 where isPresenting(id) {
                try await Task.sleep(for: .milliseconds(50))
            }
        } catch {
            entries[id]?.isReopening = false
            // Closed for a new window that will not open: the presentation ended.
            if !isPresenting(id) { presentationEnded(id) }
            return false
        }
        // A window that did not close is not replaced; closing it later is the user's.
        if isPresenting(id) {
            entries[id]?.isReopening = false
        }
        return true
    }

    /// Decides how a running presentation reacts to a screen change.
    func reaction(
        for id: PresentationSession.ID,
        previous: [CGDirectDisplayID],
        current: [CGDirectDisplayID]
    ) -> PresentationScreenPolicy.Reaction<CGDirectDisplayID> {
        guard let entry = entries[id], entry.isPresenting else { return .keep }
        // The presenter's screen from before the change: macOS may already have moved it.
        let presenterScreen = entry.presenterScreen ?? entry.presenter?.screen?.displayID
        let reaction = PresentationScreenPolicy.reaction(
            previous: previous,
            current: current,
            presentationScreen: entry.screen,
            presenterScreen: presenterScreen,
            preferred: preferredScreen(among: PresentationDisplay.connected)
        )
        if reaction == .keep, let screen = entry.presentation?.screen?.displayID {
            // macOS may have moved the window itself; remember where it is now.
            entries[id]?.screen = screen
        }
        return reaction
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

/// A connected display for the Presentation Display menu (DOC-12).
struct PresentationDisplay: Identifiable, Equatable {
    /// The window server's ID; changes between restarts.
    let id: CGDirectDisplayID
    /// Stays the same for the same display, to remember the choice (DOC-12).
    let uuid: String
    /// The name the system gives the display, e.g. in System Settings.
    let name: String

    /// The connected screens in system order (the first one has the menu bar).
    static var connected: [PresentationDisplay] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.displayID else { return nil }
            let uuid = CGDisplayCreateUUIDFromDisplayID(id)
                .flatMap { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String? } ?? String(id)
            return PresentationDisplay(id: id, uuid: uuid, name: screen.localizedName)
        }
    }
}

/// The Presentation Display menu of the focused document (DOC-12).
struct PresentationDisplayChoice {
    let displays: [PresentationDisplay]
    /// The display the presentation is on or would start on.
    let selected: CGDirectDisplayID?
    let choose: (CGDirectDisplayID) -> Void
}

extension FocusedValues {
    @Entry var presentationDisplays: PresentationDisplayChoice?
}

extension MacPresentationWindows {
    /// The menu's content, or `nil` with a single display, where there is nothing to choose.
    /// Without `choose`, the presenter's action does the move (for its presentation window).
    func displayChoice(
        for id: PresentationSession.ID,
        choose: ((CGDirectDisplayID) -> Void)? = nil
    ) -> PresentationDisplayChoice? {
        guard screens.count >= 2 else { return nil }
        return PresentationDisplayChoice(
            displays: screens,
            selected: presentationScreen(for: id),
            choose: choose ?? { [weak self] screen in self?.displayChoosers[id]?(screen) }
        )
    }
}

// MARK: - Scene content

/// Content of a presentation window. Closes itself when its document closes.
struct PresentationWindowContent: View {
    let id: PresentationSession.ID?
    @Environment(SessionRegistry.self) private var registry
    @Environment(MacPresentationWindows.self) private var windows
    @Environment(\.dismiss) private var dismiss
    @State private var window: NSWindow?
    /// SwiftUI keeps a closed window and its views alive, and the bridge reports the window
    /// again when the trial changes their content (e.g. the trial stops on close). Such a
    /// late report must not make the closed window the session's presentation again.
    @State private var isClosed = false

    var body: some View {
        if let id, let session = registry.session(for: id) {
            PresentationView(session: session)
                // Banner and end of the trial (PRO-03).
                .audienceTrial(windows.trial(for: id))
                .background(WindowBridge { newWindow in
                    guard !isClosed else { return }
                    // The audience sees a dark window whatever the Appearance setting (SET-05).
                    newWindow.appearance = NSAppearance(named: .darkAqua)
                    window = newWindow
                    windows.attachPresentation(newWindow, for: id)
                })
                .onDisappear {
                    isClosed = true
                    windows.presentationDidClose(id, window: window)
                }
                // After a click into the presentation, ⌥⌘P still ends it (DOC-05), and
                // Presentation Display still moves it (DOC-12).
                .focusedSceneValue(\.startPresentation, StartPresentationAction(isPresenting: true) {
                    windows.endPresentation(id)
                })
                .focusedSceneValue(\.presentationDisplays, windows.displayChoice(for: id))
                // A, P and N also work while the presentation is key
                // (LAY-02), except in draw mode, which locks the layout (DRAW-05).
                .focusedSceneValue(\.presenterLayout, session.drawing.isActive ? nil : session.layout)
                // Start/Stop and Reset also work after a click into the presentation; Set Timer… needs
                // the presenter, which shows its sheet (TIME-03).
                .focusedSceneValue(\.presenterTimer, FocusedPresenterTimer(session: session, showSetTimer: nil))
                .focusedSceneValue(\.timeControls, FocusedTimeControls(controller: session, showSetTimer: nil))
        } else {
            // Fallback if the document went away first: close this window. The window
            // itself, not by value, since the scene's value is non-optional.
            Color.black
                .onAppear { dismiss() }
        }
    }
}

/// The presenter window's part of DOC-04/05: registers the window, starts the presentation
/// on a second screen when the document opens, and follows screen changes while presenting.
private struct PresenterWindowModifier: ViewModifier {
    let session: PresentationSession
    @Environment(MacPresentationWindows.self) private var windows
    @Environment(SessionRegistry.self) private var registry
    @Environment(ProStore.self) private var pro
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .background(WindowBridge { window in
                // The presentation window looks the session up, so register it first.
                registry.register(session)
                windows.displayChoosers[session.id] = chooseDisplay
                if windows.attachPresenter(window, for: session.id),
                   PresentationScreenPolicy.startsWhenOpening(screenCount: NSScreen.screens.count)
                {
                    startPresentation()
                }
            })
            .onDisappear { windows.presenterDidClose(session.id) }
            .focusedSceneValue(\.startPresentation, presentationAction)
            .focusedSceneValue(\.presentationDisplays, windows.displayChoice(for: session.id, choose: chooseDisplay))
            // The toolbar button is the last item of `PresenterToolbar`, so it stays at the
            // trailing end whatever else the bar shows.
            .environment(\.startPresentation, presentationAction)
            .task(id: session.id) { await followScreenChanges() }
            // The offer when the presentation starts and when its trial ends (PRO-03). A
            // sheet on a presenter hidden behind its presentation would never be seen, and
            // would take the keys from it: it waits until the presenter is back.
            .audienceTrialOffer(windows.trial(for: session.id), isShownHere: !windows.isPresenterHidden(session.id))
    }

    /// Start Presentation, or End Presentation while it runs (DOC-05).
    private var presentationAction: StartPresentationAction {
        let isPresenting = windows.isRunning(session.id)
        return StartPresentationAction(isPresenting: isPresenting) {
            if isPresenting {
                windows.endPresentation(session.id)
            } else {
                startPresentation()
            }
        }
    }

    private func startPresentation() {
        guard !windows.showRunningPresentation(session.id) else { return }
        windows.startTrial(for: session.id, status: pro.status)
        // First, since it may move the presenter off the chosen display (DOC-12).
        windows.prepareToOpen(session.id)
        windows.rememberPresenterPlace(session.id)
        openWindow(id: PresentationScene.id, value: session.id)
    }

    /// Presentation Display (DOC-12): a running presentation moves to the display, and the
    /// presenter takes its place if it was there. A full-screen window in another Space
    /// cannot be moved: it opens again on the new display, like after a screen change.
    private func chooseDisplay(_ screen: CGDirectDisplayID) {
        guard let placement = windows.choose(screen, for: session.id) else { return }
        let id = session.id
        // Owned by `windows`, which cancels it with the document or the next move.
        Task {
            await windows.reopen(id, on: placement.presentation, movingPresenterTo: placement.presenter) {
                openWindow(id: PresentationScene.id, value: id)
            }
        }
    }

    private func followScreenChanges() async {
        var previous = NSScreen.screens.compactMap(\.displayID)
        let changes = NotificationCenter.default.notifications(named: NSApplication.didChangeScreenParametersNotification)
        for await _ in changes {
            // Changes come in bursts, and AppKit moves windows after the notification.
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return }
            let current = NSScreen.screens.compactMap(\.displayID)
            windows.refreshScreens()
            // Later notifications of the same burst find nothing new.
            guard current != previous else { continue }
            defer { previous = current }
            if case .reopen(let screen) = windows.reaction(for: session.id, previous: previous, current: current) {
                // A full-screen window in another Space cannot be moved: open a new one there.
                let id = session.id
                await windows.reopen(id, on: screen) {
                    openWindow(id: PresentationScene.id, value: id)
                }
                if Task.isCancelled { return }
                // macOS may move the presenter while the new window enters full screen.
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
            }
            guard windows.isPresenting(session.id) else { continue }
            windows.keepPresenterInPlace(session.id)
            windows.rememberPresenterPlace(session.id)
        }
    }
}

extension View {
    func presenterWindow(for session: PresentationSession) -> some View {
        modifier(PresenterWindowModifier(session: session))
    }
}

/// Hands the hosting `NSWindow` to a closure once the view is in a window.
struct WindowBridge: NSViewRepresentable {
    let onAttach: (NSWindow) -> Void

    func makeNSView(context: Context) -> BridgeView {
        BridgeView(onAttach: onAttach)
    }

    func updateNSView(_ view: BridgeView, context: Context) {}

    final class BridgeView: NSView {
        let onAttach: (NSWindow) -> Void

        init(onAttach: @escaping (NSWindow) -> Void) {
            self.onAttach = onAttach
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onAttach(window) }
        }
    }
}
#endif
