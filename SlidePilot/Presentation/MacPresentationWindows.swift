#if os(macOS)
import AppKit
import SlidePilotCore
import SwiftUI

/// Scene ID of the presentation windows; each window shows the session with the ID it opens with.
enum PresentationScene {
    static let id = "presentation"
}

/// AppKit glue for the presentation windows (DOC-04, DOC-05, DOC-06, DOC-12). SwiftUI on
/// macOS 26 cannot choose a screen, enter full screen or keep another window key, see
/// docs/prototypes/external-display.md. All of that stays in this file.
///
/// The order of events is decided by one `PresentationWindowLifecycle` per document (Core);
/// this type sends it the window's events and performs the effects it returns.
@MainActor
@Observable
final class MacPresentationWindows {
    typealias Lifecycle = PresentationWindowLifecycle<CGDirectDisplayID>

    private struct Entry {
        weak var presenter: NSWindow?
        /// The adopted presentation window (`Lifecycle.Effect.adoptWindow`).
        weak var presentation: NSWindow?
        /// Asks SwiftUI for a new presentation window of the document (`openWindow`).
        var openWindow: (() -> Void)?
        /// Where the presenter was before the last screen change, so it can be put back.
        var presenterFrame: CGRect?
        var presenterScreen: CGDirectDisplayID?
        /// The frame of `presenterScreen` at that time, to convert `presenterFrame`.
        var presenterScreenFrame: CGRect?
        /// The connected screens at that time: moves after a screen change are macOS's, not the user's.
        var screensAtPresenterPlace: [CGDirectDisplayID] = []
        var presenterMoves: Task<Void, Never>?
        var keyChanges: Task<Void, Never>?
        /// Follow the adopted presentation window: its screen and the start of full screen.
        var presentationObservers: [Task<Void, Never>] = []
        var didStartEnteringFullScreen = false
        /// Full screen and keyboard for the adopted window, or closing it right after it
        /// attached (End or a reopen came while it opened).
        var windowSetup: Task<Void, Never>?
        /// Gives up on a requested window that never attaches (`Lifecycle.openingTimeout`).
        var openingTimeout: Task<Void, Never>?
        /// After a screen change: when to put the presenter back, 2 s after the new window
        /// was asked for, since macOS may move it while that window enters full screen.
        var presenterRestoreDue: ContinuousClock.Instant?
        var presenterRestore: Task<Void, Never>?

        /// Stops following the presentation window; it closed or the document did.
        mutating func detachPresentation() {
            presentation = nil
            presentationObservers.forEach { $0.cancel() }
            presentationObservers = []
            windowSetup?.cancel()
            windowSetup = nil
            presenterRestore?.cancel()
            presenterRestore = nil
        }
    }

    /// The trial of each document's presentation window while Pro is missing (PRO-03).
    private var trials: [PresentationSession.ID: AudienceOutputTrial] = [:]
    /// The trial start offer of this launch, shared by all documents' presentation windows.
    private let trialStartOffers = TrialStartOffers()
    /// The documents whose presenter is hidden behind its full-screen presentation.
    private var hiddenPresenters: Set<PresentationSession.ID> = []
    /// Each document's presentation lifecycle; a missing one is idle. Observable, so Start
    /// and End Presentation and the Presentation Display checkmark follow it (DOC-05, DOC-12).
    private var lifecycles: [PresentationSession.ID: Lifecycle] = [:]
    /// The connected screens in system order, for the Presentation Display menu (DOC-12).
    private(set) var screens: [PresentationDisplay] = PresentationDisplay.connected
    /// The display chosen for each set of displays (DOC-12).
    private var displayPreferences = PresentationDisplayPreferences(
        storedValue: UserDefaults.standard.dictionary(forKey: PresentationDisplayPreferences.key)
    )

    @ObservationIgnored private var entries: [PresentationSession.ID: Entry] = [:]
    /// Screens for the presentation windows about to open, consumed in order by their
    /// placement, which does not know which window it places (several documents can open
    /// at once). An entry its window did not use goes when that window attaches.
    @ObservationIgnored private var pendingScreens: [(id: PresentationSession.ID, screen: CGDirectDisplayID?)] = []

    func trial(for id: PresentationSession.ID) -> AudienceOutputTrial? {
        trials[id]
    }

    /// Whether the presenter window cannot be seen because its presentation runs in full
    /// screen on the same screen. Sheets that must be seen wait until this is `false`.
    func isPresenterHidden(_ id: PresentationSession.ID) -> Bool {
        hiddenPresenters.contains(id)
    }

    /// Whether the document presents, for Start and End Presentation (DOC-05). Observable;
    /// true from Start until the window is gone, also while it opens on another screen.
    func isRunning(_ id: PresentationSession.ID) -> Bool {
        lifecycle(id).isRunning
    }

    private func lifecycle(_ id: PresentationSession.ID) -> Lifecycle {
        lifecycles[id] ?? Lifecycle()
    }

    // MARK: Events

    /// Starts the presentation (DOC-05): on the display chosen for these screens (DOC-12),
    /// else the default; if that display holds the presenter, the presenter moves first.
    /// Shows a running presentation again; does nothing while one opens or closes.
    func start(_ id: PresentationSession.ID, status: ProStatus) {
        let placement = startPlacement(for: id)
        send(.start(Lifecycle.Destination(screen: placement.presentation, presenterScreen: placement.presenter)), to: id, status: status)
    }

    /// Ends the presentation (DOC-05), also in full screen in its own Space, and also while
    /// its window still opens or moves to another screen.
    func endPresentation(_ id: PresentationSession.ID) {
        send(.end, to: id)
    }

    /// Returns `true` when the document window is seen for the first time. `openWindow`
    /// asks SwiftUI for a presentation window of this document.
    func attachPresenter(_ window: NSWindow, for id: PresentationSession.ID, openWindow: @escaping () -> Void) -> Bool {
        let isNew = entries[id]?.presenter == nil
        entries[id, default: Entry()].presenter = window
        entries[id]?.openWindow = openWindow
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
        send(.documentClosed, to: id)
        entries[id]?.presenterMoves?.cancel()
        entries[id]?.keyChanges?.cancel()
        entries[id]?.openingTimeout?.cancel()
        entries[id]?.detachPresentation()
        entries[id] = nil
        lifecycles[id] = nil
        pendingScreens.removeAll { $0.id == id }
        hiddenPresenters.remove(id)
        trials[id] = nil
    }

    /// A presentation window of the document reported itself. A window reports again when
    /// its content changes; only a new one is an event.
    func attachPresentation(_ window: NSWindow, for id: PresentationSession.ID) {
        guard entries[id]?.presentation !== window else { return }
        // Its placement used the queue, or it did not need it.
        if let index = pendingScreens.firstIndex(where: { $0.id == id }) {
            pendingScreens.remove(at: index)
        }
        send(.windowAttached, to: id, window: window)
        // A stray window of a closed document leaves nothing behind.
        if entries[id]?.presenter == nil, !lifecycle(id).isRunning {
            entries[id] = nil
        }
    }

    /// The presentation window closed. Ignores a late call from a window that was already
    /// replaced or never adopted. Without a window (its view closed before it reported
    /// one) it only counts while a window is opening.
    func presentationDidClose(_ id: PresentationSession.ID, window: NSWindow?) {
        guard let entry = entries[id] else { return }
        if let window {
            guard entry.presentation === window else { return }
        } else {
            guard entry.presentation == nil, case .opening = lifecycle(id).state else { return }
        }
        entries[id]?.detachPresentation()
        send(.windowClosed, to: id)
    }

    /// Presentation Display (DOC-12): remembers the display for the connected set, and moves
    /// a running presentation there; if the presenter is on it, the two swap. A full-screen
    /// window in another Space cannot be moved: it opens again on the new display.
    func chooseDisplay(_ screen: CGDirectDisplayID, for id: PresentationSession.ID) {
        let displays = PresentationDisplay.connected
        if let uuid = displays.first(where: { $0.id == screen })?.uuid {
            displayPreferences.remember(uuid, among: displays.map(\.uuid))
            UserDefaults.standard.set(displayPreferences.storedValue, forKey: PresentationDisplayPreferences.key)
        }
        // Also while the window opens or moves: then the current screen is where it is going.
        guard isRunning(id), let current = presentationScreen(id), current != screen else { return }
        let placement = PresentationScreenPolicy.move(
            to: screen,
            presentationScreen: current,
            presenterScreen: entries[id]?.presenter?.screen?.displayID
        )
        send(.reopen(Lifecycle.Destination(screen: placement.presentation, presenterScreen: placement.presenter)), to: id)
    }

    /// Handles a change of the connected screens, after the waits in the presenter's
    /// `followScreenChanges`. Returns `true` when the presentation reopens on another screen.
    func screensChanged(_ id: PresentationSession.ID, previous: [CGDirectDisplayID], current: [CGDirectDisplayID]) -> Bool {
        guard isRunning(id), let entry = entries[id] else { return false }
        // The presenter's screen from before the change: macOS may already have moved it.
        let presenterScreen = entry.presenterScreen ?? entry.presenter?.screen?.displayID
        let reaction = PresentationScreenPolicy.reaction(
            previous: previous,
            current: current,
            presentationScreen: lifecycle(id).screen,
            presenterScreen: presenterScreen,
            preferred: preferredScreen(among: PresentationDisplay.connected)
        )
        if case .reopen(let screen) = reaction {
            send(.reopen(Lifecycle.Destination(screen: screen, restoresPresenter: true)), to: id)
            return true
        }
        guard lifecycle(id).isPresenting else { return false }
        // macOS may have moved the window itself; these screens are handled now.
        if let screen = entry.presentation?.screen?.displayID {
            send(.windowMoved(to: screen), to: id)
        }
        keepPresenterInPlace(id)
        rememberPresenterPlace(id)
        // The presenter may now share the presentation's screen (a closed lid) or have its
        // own again: hand out the keyboard by the same rule as when the window opened.
        applyKeyboard(id, onlyIfActive: true)
        return false
    }

    /// Sends `event` to the document's lifecycle and performs the effects. `window` is the
    /// window that attached, `status` the Pro status for a new trial.
    private func send(
        _ event: Lifecycle.Event,
        to id: PresentationSession.ID,
        window: NSWindow? = nil,
        status: ProStatus? = nil
    ) {
        var next = lifecycle(id)
        let effects = next.handle(event)
        // Stored before the effects run: closing a window can report back at once.
        if next != lifecycle(id) {
            lifecycles[id] = next.isRunning ? next : nil
        }
        for effect in effects {
            perform(effect, for: id, window: window, status: status)
        }
        updateHiddenPresenter(id, keyWindow: nil)
    }

    private func perform(_ effect: Lifecycle.Effect, for id: PresentationSession.ID, window: NSWindow?, status: ProStatus?) {
        switch effect {
        case .startTrial:
            guard let status else { return }
            // Every presentation window is audience output, also on a single screen (ADR 0020).
            let trial = trials[id] ?? AudienceOutputTrial(startOffers: trialStartOffers)
            trials[id] = trial
            trial.start(status: status)
        case .stopTrial(let keepingPendingOffer):
            trials[id]?.stop(keepingPendingOffer: keepingPendingOffer)
        case .movePresenter(let screen):
            movePresenter(id, to: screen)
        case .rememberPresenterPlace:
            rememberPresenterPlace(id)
        case .openWindow(let screen):
            openPresentationWindow(id, on: screen)
        case .adoptWindow:
            if let window { adopt(window, for: id) }
        case .rejectWindow:
            window?.close()
        case .setUpWindow:
            if let window = entries[id]?.presentation { setUp(window, for: id) }
        case .restorePresenterPlace:
            restorePresenterPlace(id)
        case .showWindow:
            showPresentation(id)
        case .closeWindow:
            guard let presentation = entries[id]?.presentation else { return }
            if window === presentation {
                // It only just attached, from inside the view's move into the window: close
                // it once SwiftUI has finished setting it up, so its onDisappear comes.
                entries[id]?.windowSetup?.cancel()
                entries[id]?.windowSetup = Task { [weak self] in
                    guard !Task.isCancelled, self?.entries[id]?.presentation === presentation else { return }
                    presentation.close()
                }
            } else {
                presentation.close()
            }
        }
    }

    // MARK: Effects

    /// Opens the presentation window directly on `screen`, so it never shows up on the
    /// presenter's screen first (see `placement()`).
    private func openPresentationWindow(_ id: PresentationSession.ID, on screen: CGDirectDisplayID?) {
        pendingScreens.append((id: id, screen: screen))
        entries[id, default: Entry()].presenterRestoreDue = ContinuousClock.now + .seconds(2)
        // Already now, so nothing shows on the presenter just before it is covered.
        let keyboard = Lifecycle.keyboardWindow(presentationScreen: screen, presenterScreen: entries[id]?.presenter?.screen?.displayID)
        updateHiddenPresenter(id, keyWindow: keyboard)
        entries[id]?.openingTimeout?.cancel()
        entries[id]?.openingTimeout = Task { [weak self] in
            try? await Task.sleep(for: Lifecycle.openingTimeout)
            guard !Task.isCancelled, let self else { return }
            self.pendingScreens.removeAll { $0.id == id }
            self.send(.windowDidNotOpen, to: id)
        }
        guard let openWindow = entries[id]?.openWindow else {
            // No presenter to open it from: nothing will come.
            entries[id]?.openingTimeout?.cancel()
            pendingScreens.removeAll { $0.id == id }
            send(.windowDidNotOpen, to: id)
            return
        }
        openWindow()
    }

    /// The window becomes the document's presentation window.
    private func adopt(_ window: NSWindow, for id: PresentationSession.ID) {
        entries[id, default: Entry()].detachPresentation()
        entries[id]?.presentation = window
        entries[id]?.didStartEnteringFullScreen = false
        entries[id]?.openingTimeout?.cancel()
        entries[id]?.openingTimeout = nil
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        // Both end in detachPresentation, with the window or the document.
        // A notification already on its way when the window was replaced must not count for
        // the next one: each body checks that the window is still the adopted one.
        let screenChanges = NotificationCenter.default.notifications(named: NSWindow.didChangeScreenNotification, object: window)
        let fullScreen = NotificationCenter.default.notifications(named: NSWindow.willEnterFullScreenNotification, object: window)
        let willClose = NotificationCenter.default.notifications(named: NSWindow.willCloseNotification, object: window)
        entries[id]?.presentationObservers = [
            Task { [weak self] in
                for await _ in screenChanges where self?.entries[id]?.presentation === window {
                    self?.presentationDidChangeScreen(id)
                }
            },
            Task { [weak self] in
                for await _ in fullScreen where self?.entries[id]?.presentation === window {
                    self?.entries[id]?.didStartEnteringFullScreen = true
                }
            },
            // The close is reported by the view's onDisappear, which SwiftUI may skip for a
            // window closed right after it opened. Then this ends the wait, so the
            // presentation never stays running without a window.
            Task { [weak self] in
                for await _ in willClose {
                    // As long as the close was given before; onDisappear normally comes first.
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    self?.presentationDidClose(id, window: window)
                }
            },
        ]
    }

    /// Enters full screen and hands out the keyboard (DOC-05, DOC-06). The window is briefly
    /// key while it opens; then the presenter takes the keyboard back, unless the
    /// presentation shares its screen.
    private func setUp(_ window: NSWindow, for id: PresentationSession.ID) {
        entries[id]?.windowSetup?.cancel()
        entries[id]?.windowSetup = Task { [weak self] in
            // Full screen is ignored while SwiftUI is still setting up the new window.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, self.isPresenting(window, for: id) else { return }
            // Safety net if the placement went to another screen than chosen.
            if !window.styleMask.contains(.fullScreen), let screen = self.lifecycle(id).screen,
               window.screen?.displayID != screen,
               let target = NSScreen.screens.first(where: { $0.displayID == screen })
            {
                window.setFrame(PresenterWindowSize.frame(centeredIn: target.visibleFrame), display: true)
            }
            if !window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
            self.applyKeyboard(id, onlyIfActive: false)
            // macOS may still have ignored it; then the presentation would stay a window.
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, self.isPresenting(window, for: id),
                  self.lifecycle(id).retriesFullScreen(
                      isFullScreen: window.styleMask.contains(.fullScreen),
                      didStartEntering: self.entries[id]?.didStartEnteringFullScreen == true
                  )
            else { return }
            window.toggleFullScreen(nil)
            self.applyKeyboard(id, onlyIfActive: false)
        }
    }

    private func isPresenting(_ window: NSWindow, for id: PresentationSession.ID) -> Bool {
        lifecycle(id).isPresenting && entries[id]?.presentation === window
    }

    /// After a screen change, once the new window is there and 2 s have passed since it was
    /// asked for: puts the presenter back if macOS moved it onto the presentation's screen.
    private func restorePresenterPlace(_ id: PresentationSession.ID) {
        guard let window = entries[id]?.presentation else { return }
        let due = entries[id]?.presenterRestoreDue ?? .now
        entries[id]?.presenterRestore?.cancel()
        entries[id]?.presenterRestore = Task { [weak self] in
            try? await Task.sleep(until: due, clock: .continuous)
            guard !Task.isCancelled, let self, self.isPresenting(window, for: id) else { return }
            self.keepPresenterInPlace(id)
            self.rememberPresenterPlace(id)
            self.applyKeyboard(id, onlyIfActive: true)
        }
    }

    /// Brings the running presentation to the front.
    private func showPresentation(_ id: PresentationSession.ID) {
        guard let window = entries[id]?.presentation else { return }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.orderFront(nil)
        applyKeyboard(id, onlyIfActive: false)
    }

    // MARK: Keyboard and the hidden presenter (DOC-06)

    /// Where the presentation is for decisions about the presenter (see `Lifecycle`).
    private func presentationScreen(_ id: PresentationSession.ID) -> CGDirectDisplayID? {
        lifecycle(id).presentationScreen(windowScreen: entries[id]?.presentation?.screen?.displayID)
    }

    /// Gives the keyboard to the window `Lifecycle.keyboardWindow` names. With
    /// `onlyIfActive`, only while one of the document's two windows has it, so a screen
    /// change does not take it from another document.
    private func applyKeyboard(_ id: PresentationSession.ID, onlyIfActive: Bool) {
        guard lifecycle(id).isPresenting, let entry = entries[id], let presentation = entry.presentation else { return }
        if onlyIfActive, entry.presenter?.isKeyWindow != true, !presentation.isKeyWindow { return }
        let keyboard = Lifecycle.keyboardWindow(
            presentationScreen: presentationScreen(id),
            presenterScreen: entry.presenter?.screen?.displayID
        )
        switch keyboard {
        case .presentation: presentation.makeKeyAndOrderFront(nil)
        case .presenter: entry.presenter?.makeKeyAndOrderFront(nil)
        }
        updateHiddenPresenter(id, keyWindow: keyboard)
    }

    /// Follows which of the two windows has the keyboard: switching to the presenter's
    /// Space shows it again, going back to the presentation hides it.
    private func keyWindowDidChange(_ id: PresentationSession.ID) {
        guard let entry = entries[id] else { return }
        let keyWindow: Lifecycle.Window? = if entry.presenter?.isKeyWindow == true {
            .presenter
        } else if entry.presentation?.isKeyWindow == true {
            .presentation
        } else {
            nil
        }
        updateHiddenPresenter(id, keyWindow: keyWindow)
    }

    private func updateHiddenPresenter(_ id: PresentationSession.ID, keyWindow: Lifecycle.Window?) {
        let wasHidden = hiddenPresenters.contains(id)
        let isHidden = lifecycle(id).presenterIsHidden(
            presentationScreen: presentationScreen(id),
            presenterScreen: entries[id]?.presenter?.screen?.displayID,
            keyWindow: keyWindow,
            wasHidden: wasHidden
        )
        if isHidden != wasHidden {
            if isHidden { hiddenPresenters.insert(id) } else { hiddenPresenters.remove(id) }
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
        if isRunning(id), let screen = presentationScreen(id) {
            return screen
        }
        return startPlacement(for: id).presentation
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
    /// it swaps with the presentation (DOC-12). A full-screen presenter cannot be moved by
    /// its frame: it stays, and the presentation then hides it (see DOC-12).
    private func movePresenter(_ id: PresentationSession.ID, to screen: CGDirectDisplayID) {
        guard let presenter = entries[id]?.presenter, let oldScreen = presenter.screen,
              oldScreen.displayID != screen,
              let target = NSScreen.screens.first(where: { $0.displayID == screen })
        else { return }
        if presenter.styleMask.contains(.fullScreen) { return }
        let frame = PresentationScreenPolicy.frame(presenter.frame, savedOn: oldScreen.frame, screenNowAt: target.frame)
        presenter.setFrame(presenter.constrainFrameRect(frame, to: target), display: true)
        presenter.makeKeyAndOrderFront(nil)
    }

    // MARK: Presenter place after screen changes (DOC-05)

    /// Remembers where the presenter window is now.
    private func rememberPresenterPlace(_ id: PresentationSession.ID) {
        guard let presenter = entries[id]?.presenter else { return }
        entries[id]?.presenterFrame = presenter.frame
        entries[id]?.presenterScreen = presenter.screen?.displayID
        entries[id]?.presenterScreenFrame = presenter.screen?.frame
        entries[id]?.screensAtPresenterPlace = NSScreen.screens.compactMap(\.displayID)
    }

    /// Whether the connected screens are the ones handled last, so a move is the user's
    /// and not macOS's during a screen change.
    private func screensAreHandled(_ id: PresentationSession.ID) -> Bool {
        entries[id]?.screensAtPresenterPlace == NSScreen.screens.compactMap(\.displayID)
    }

    /// A move by the user while presenting becomes the place to return to.
    private func presenterDidMove(_ id: PresentationSession.ID) {
        guard lifecycle(id).isPresenting, screensAreHandled(id) else { return }
        rememberPresenterPlace(id)
    }

    /// The user moved the presentation's full-screen Space to another display (Mission
    /// Control): later screen changes are judged by where it is now.
    private func presentationDidChangeScreen(_ id: PresentationSession.ID) {
        guard screensAreHandled(id), let screen = entries[id]?.presentation?.screen?.displayID else { return }
        send(.windowMoved(to: screen), to: id)
    }

    /// Puts the presenter window back if macOS moved it onto the presentation's screen
    /// during a screen change (hardware test M3).
    private func keepPresenterInPlace(_ id: PresentationSession.ID) {
        guard let entry = entries[id], let presenter = entry.presenter, let frame = entry.presenterFrame,
              let oldScreenFrame = entry.presenterScreenFrame,
              let screen = NSScreen.screens.first(where: { $0.displayID == entry.presenterScreen })
        else { return }
        let screens = NSScreen.screens.compactMap(\.displayID)
        let current = presenter.screen?.displayID
        guard PresentationScreenPolicy.presenterShouldReturn(
            from: current,
            to: entry.presenterScreen,
            presentationScreen: presentationScreen(id),
            screens: screens
        ) else { return }
        let restored = PresentationScreenPolicy.frame(frame, savedOn: oldScreenFrame, screenNowAt: screen.frame)
        // The screen may have a smaller resolution now.
        presenter.setFrame(presenter.constrainFrameRect(restored, to: screen), display: true)
        presenter.makeKeyAndOrderFront(nil)
    }

    // MARK: Window placement

    /// Opens the presentation window directly on the chosen screen, so it never shows up
    /// on the presenter's screen first. Sized like a new presenter window, so leaving full
    /// screen gives a normal window (DOC-05). `WindowPlacement` uses top-left coordinates
    /// relative to the screen with the menu bar.
    func placement() -> WindowPlacement {
        let next = pendingScreens.isEmpty ? nil : pendingScreens.removeFirst().screen
        let screens = NSScreen.screens
        guard let primary = screens.first,
              let target = screens.first(where: { $0.displayID == next }) ?? screens.first
        else { return WindowPlacement() }
        let frame = PresenterWindowSize.frame(centeredIn: target.visibleFrame)
        let position = CGPoint(x: frame.minX, y: primary.frame.maxY - frame.maxY)
        return WindowPlacement(position, size: frame.size)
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
    /// The presenter and its presentation window offer the same menu.
    func displayChoice(for id: PresentationSession.ID) -> PresentationDisplayChoice? {
        guard screens.count >= 2 else { return nil }
        return PresentationDisplayChoice(
            displays: screens,
            selected: presentationScreen(for: id),
            choose: { [weak self] screen in self?.chooseDisplay(screen, for: id) }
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
                .reportsAudienceScreen(to: session.audience)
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
                // A, P and N also work while the presentation is key (LAY-02), except in draw
                // mode, which locks the layout (DRAW-05, `CommandRules`).
                .focusedSceneValue(\.presenterLayout, session.layout)
                // Start/Stop and Reset also work after a click into the presentation; Set Timer… needs
                // the presenter, which shows its sheet (TIME-03).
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
        let id = session.id
        let openPresentation = { [openWindow] in openWindow(id: PresentationScene.id, value: id) }
        return content
            .background(WindowBridge { window in
                // The presentation window looks the session up, so register it first.
                registry.register(session)
                if windows.attachPresenter(window, for: id, openWindow: openPresentation),
                   PresentationScreenPolicy.startsWhenOpening(screenCount: NSScreen.screens.count)
                {
                    windows.start(id, status: pro.status)
                }
            })
            .onDisappear { windows.presenterDidClose(id) }
            .focusedSceneValue(\.startPresentation, presentationAction)
            .focusedSceneValue(\.presentationDisplays, windows.displayChoice(for: id))
            // The toolbar button is the last item of `PresenterToolbar`, so it stays at the
            // trailing end whatever else the bar shows.
            .environment(\.startPresentation, presentationAction)
            .task(id: id) { await followScreenChanges() }
            // The offer when the presentation starts and when its trial ends (PRO-03). A
            // sheet on a presenter hidden behind its presentation would never be seen, and
            // would take the keys from it: it waits until the presenter is back.
            .audienceTrialOffer(windows.trial(for: id), isShownHere: !windows.isPresenterHidden(id))
            // The questions of iCloud sync wait for the same (`PresentationSession.mayAskQuestions`).
            .onChange(of: windows.isPresenterHidden(id), initial: true) { _, isHidden in
                session.isPresenterHidden = isHidden
            }
    }

    /// Start Presentation, or End Presentation while it runs (DOC-05). It runs from Start
    /// until its window is gone, so a second click or ⌥⌘P while it opens ends it.
    private var presentationAction: StartPresentationAction {
        let isRunning = windows.isRunning(session.id)
        return StartPresentationAction(isPresenting: isRunning) {
            if isRunning {
                windows.endPresentation(session.id)
            } else {
                windows.start(session.id, status: pro.status)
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
            if windows.screensChanged(session.id, previous: previous, current: current) {
                // macOS may move the presenter while the new window enters full screen; it
                // is put back once that window is there (`restorePresenterPlace`).
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
            }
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
