import CoreGraphics

/// Where the Mac presentation window goes (DOC-05, changed).
///
/// Screens are given in system order (the first one has the menu bar) and identified by
/// any stable ID, so the rules stay testable without AppKit.
public enum PresentationScreenPolicy {
    /// What to do with a running presentation after the connected screens changed.
    public enum Reaction<ScreenID: Hashable>: Hashable {
        case keep
        /// Close the presentation window and open it again on this screen. A full-screen
        /// window in another Space cannot be moved (see docs/prototypes/external-display.md).
        case reopen(on: ScreenID)
    }

    /// Opening a document starts the presentation only if a second screen is connected.
    public static func startsWhenOpening(screenCount: Int) -> Bool {
        screenCount >= 2
    }

    /// The screen for a new presentation window. Like the old app this is the second screen,
    /// unless the presenter window is on it; then it is the first other screen. With one
    /// screen the presentation shares it (full screen in its own Space).
    public static func screen<ScreenID: Hashable>(in screens: [ScreenID], presenterScreen: ScreenID?) -> ScreenID? {
        guard screens.count >= 2 else { return screens.first }
        if screens[1] != presenterScreen { return screens[1] }
        return screens.first { $0 != presenterScreen }
    }

    /// Where the presentation and the presenter go (DOC-12). `presenter` is `nil` when the
    /// presenter window stays where it is.
    public struct Placement<ScreenID: Hashable>: Hashable {
        public let presentation: ScreenID?
        public let presenter: ScreenID?

        public init(presentation: ScreenID?, presenter: ScreenID? = nil) {
            self.presentation = presentation
            self.presenter = presenter
        }
    }

    /// The screens for a new presentation (DOC-05, DOC-12). The display chosen last for the
    /// same set of screens wins over the default rule; if the presenter is on it, the
    /// presenter goes to the screen the default rule would have used, so the two swap.
    public static func placement<ScreenID: Hashable>(
        in screens: [ScreenID],
        presenterScreen: ScreenID?,
        preferred: ScreenID?
    ) -> Placement<ScreenID> {
        guard screens.count >= 2, let preferred, screens.contains(preferred) else {
            return Placement(presentation: screen(in: screens, presenterScreen: presenterScreen))
        }
        guard preferred == presenterScreen else { return Placement(presentation: preferred) }
        let others = screens.filter { $0 != preferred }
        // The second screen if it is free, else the first other one, like the default rule.
        let presenter = screens[1] != preferred ? screens[1] : others.first
        return Placement(presentation: preferred, presenter: presenter)
    }

    /// The screens after the presenter chose `target` for a running presentation (DOC-12).
    /// If the presenter window is on `target`, it takes the presentation's screen: the two
    /// swap. A presentation that shared the presenter's screen leaves the presenter there.
    public static func move<ScreenID: Hashable>(
        to target: ScreenID,
        presentationScreen: ScreenID?,
        presenterScreen: ScreenID?
    ) -> Placement<ScreenID> {
        guard target == presenterScreen, let presentationScreen, presentationScreen != target else {
            return Placement(presentation: target)
        }
        return Placement(presentation: target, presenter: presentationScreen)
    }

    /// Whether the presentation hides the presenter window: it runs in full screen in its
    /// own Space on the presenter's screen (a single screen, or the user's choice). The
    /// presentation then keeps the keyboard, and the presenter shows nothing that needs
    /// to be seen until it is back; on separate screens the presenter gets the keyboard.
    public static func presentationHidesPresenter<ScreenID: Hashable>(
        presentationScreen: ScreenID?,
        presenterScreen: ScreenID?
    ) -> Bool {
        guard let presentationScreen, let presenterScreen else { return false }
        return presentationScreen == presenterScreen
    }

    /// Reaction to a screen change while presenting.
    ///
    /// - A screen added while the presentation shares the presenter's screen takes over
    ///   the presentation; the display chosen last for the new set of screens first
    ///   (DOC-12). A presentation that already has its own screen stays there.
    /// - If the presentation's screen was removed, it reopens on a remaining screen.
    public static func reaction<ScreenID: Hashable>(
        previous: [ScreenID],
        current: [ScreenID],
        presentationScreen: ScreenID?,
        presenterScreen: ScreenID?,
        preferred: ScreenID? = nil
    ) -> Reaction<ScreenID> {
        guard let presentationScreen else { return .keep }
        guard current.contains(presentationScreen) else {
            if let preferred, preferred != presenterScreen, current.contains(preferred) {
                return .reopen(on: preferred)
            }
            return screen(in: current, presenterScreen: presenterScreen).map { .reopen(on: $0) } ?? .keep
        }
        let added = current.filter { !previous.contains($0) && $0 != presenterScreen }
        if presentationScreen == presenterScreen, let newScreen = added.first {
            if let preferred, added.contains(preferred) {
                return .reopen(on: preferred)
            }
            return .reopen(on: newScreen)
        }
        return .keep
    }

    /// Whether the presenter window should go back to the screen it was on before a screen
    /// change. macOS can move it to a newly connected screen (back to where it was in an
    /// earlier session), so it would end up behind the presentation that took that screen.
    public static func presenterShouldReturn<ScreenID: Hashable>(
        from currentScreen: ScreenID?,
        to previousScreen: ScreenID?,
        presentationScreen: ScreenID?,
        screens: [ScreenID]
    ) -> Bool {
        guard let currentScreen, let previousScreen, currentScreen != previousScreen,
              screens.contains(previousScreen)
        else { return false }
        return currentScreen == presentationScreen
    }

    /// Where a window frame saved on a screen lies now. Window frames are global, with the
    /// origin on the screen with the menu bar, so they shift when another screen becomes
    /// the main screen: keep the frame's offset from its screen instead.
    public static func frame(_ frame: CGRect, savedOn oldScreenFrame: CGRect, screenNowAt newScreenFrame: CGRect) -> CGRect {
        frame.offsetBy(dx: newScreenFrame.minX - oldScreenFrame.minX, dy: newScreenFrame.minY - oldScreenFrame.minY)
    }
}
