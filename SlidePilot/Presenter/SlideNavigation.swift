import SlidePilotCore
import SwiftUI

/// Previous Slide, Next Slide, First and Last Slide, the frame commands and Go Back in the
/// Presentation menu (NAV-02, NAV-03, NAV-10).
/// The ⌃⌘ arrow items are visible, since SwiftUI cannot hide a menu item and keep its
/// shortcut. Plain arrows stay out of the menu: as key equivalents
/// they would win over text fields such as the notes editor.
struct SlideNavigationMenuItems: View {
    @FocusedValue(\.windowCommands) private var commands

    var body: some View {
        // In a remote window they change the slides on its host (REM-07).
        Button("Previous Slide") {
            if let session = commands?.session(for: .previousSlide) {
                session.showPreviousPage()
            } else {
                commands?.remote(for: .previousSlide)?.showPreviousSlide()
            }
        }
            .keyboardShortcut(.leftArrow, modifiers: [.control, .command])
            .disabled(!isEnabled(.previousSlide))
        Button("Next Slide") {
            if let session = commands?.session(for: .nextSlide) {
                session.nextSlideCommand()
            } else {
                commands?.remote(for: .nextSlide)?.showNextSlide()
            }
        }
            .keyboardShortcut(.rightArrow, modifiers: [.control, .command])
            .disabled(!isEnabled(.nextSlide))
        SlideJumpMenuItems(session: commands?.session(for: .firstLastSlide), assignsShortcuts: true)
        FrameMenuItems(session: commands?.session(for: .frame), assignsShortcuts: true)
        Button("Go Back") { commands?.session(for: .goBack)?.goBack() }
            .keyboardShortcut("g", modifiers: .control)
            .disabled(commands?.session(for: .goBack)?.canGoBack != true)
    }

    /// On in a presenter whose session allows slide changes (always for now, NAV-04) and in a
    /// connected remote.
    private func isEnabled(_ command: CommandRules.Command) -> Bool {
        if let session = commands?.session(for: command) { return session.allowsPageSwitching }
        return commands?.remote(for: command) != nil
    }
}

/// First Slide and Last Slide (NAV-02): the menu bar's way to Home and End, which many
/// keyboards lack, and on iPhone and iPad also part of the toolbar's Navigation menu. Jumps that
/// count for Go Back and never start the timer, like Home and End (NAV-03, TIME-05).
struct SlideJumpMenuItems: View {
    let session: PresentationSession?
    /// Only the menu bar declares the shortcuts, so they exist once.
    var assignsShortcuts = false

    var body: some View {
        Button { session?.showFirstPage() } label: { label("First Slide", "arrow.backward.to.line") }
            .shortcut(assignsShortcuts ? .upArrow : nil)
            .disabled(session?.allowsPageSwitching != true || session?.position.isOnFirstPage != false)
        Button { session?.showLastPage() } label: { label("Last Slide", "arrow.forward.to.line") }
            .shortcut(assignsShortcuts ? .downArrow : nil)
            .disabled(session?.allowsPageSwitching != true || session?.position.isOnLastPage != false)
    }

    /// No symbols in the menu bar, where the slide items have none either.
    @ViewBuilder private func label(_ title: LocalizedStringKey, _ systemImage: String) -> some View {
        if assignsShortcuts { Text(title) } else { Label(title, systemImage: systemImage) }
    }
}

private extension View {
    /// ⌃⌘↑ and ⌃⌘↓, beside ⌃⌘← and ⌃⌘→ of Previous and Next Slide.
    @ViewBuilder func shortcut(_ key: KeyEquivalent?) -> some View {
        if let key {
            keyboardShortcut(key, modifiers: [.control, .command])
        } else {
            self
        }
    }
}

extension PresentationSession {
    /// "Next slide" of the presenter (keyboard, menu, swipe, VoiceOver's adjustable action)
    /// and of a remote controller (REM-05). Only this and `nextFrameCommand()` may start the
    /// timer on the first use, after Reset Time only from the first page (NAV-09, TIME-05).
    /// Links and the navigator call `showNextPage()` or `show(page:)` directly.
    func nextSlideCommand() {
        guard !endFinishedBreak() else { return }
        // A blocked slide change does not start the timer either (NAV-04).
        guard allowsPageSwitching else { return }
        let page = currentPage
        showNextPage()
        timer.nextSlideCommandWasUsed(fromPage: page)
    }

    /// The presenter's own "next frame" (NAV-10); starts the timer like "next slide".
    func nextFrameCommand() {
        guard !endFinishedBreak() else { return }
        guard allowsPageSwitching else { return }
        let page = currentPage
        showNextFrame()
        timer.nextSlideCommandWasUsed(fromPage: page)
    }
}

extension View {
    /// The presenter's Go Back toolbar button (NAV-03) and, on iPad, swipes to change slides (NAV-01).
    func presenterNavigation(_ session: PresentationSession) -> some View {
        modifier(PresenterNavigation(session: session))
    }

    /// Two-finger swipes on the presenter's current slide (iPad and iPhone): what they do
    /// is `SlideGestures.twoFingerSwipe`, the next or previous frame (NAV-10), and in draw
    /// mode, where one finger draws, the next or previous slide (NAV-01).
    @ViewBuilder
    func twoFingerSwipes(_ session: PresentationSession) -> some View {
        #if os(iOS)
        background {
            TwoFingerSwipeArea(
                // On while zoomed, where two fingers move the slide: it still marks a touch
                // with two fingers for the one-finger swipe.
                isEnabled: session.slideGestures(on: .currentSlide, isZoomed: false).twoFingerSwipe != .nothing,
                canSwipe: { session.twoFingerSwipeAction != .nothing },
                touchesHadTwoFingers: { session.touchesHadTwoFingers = $0 },
                swiped: { session.twoFingerSwipe($0) }
            )
        }
        #else
        self
        #endif
    }
}

extension PresentationSession {
    /// What a two-finger swipe on the current slide does now. The zoom is taken where a
    /// running zoom animation ends, so a swipe right after zooming out counts.
    var twoFingerSwipeAction: SlideGestures.Swipe {
        slideGestures(on: .currentSlide, isZoomed: zoom.target.isZoomed).twoFingerSwipe
    }

    /// Goes the way of a two-finger swipe through the same commands as the menu and keys,
    /// so Go Back and the timer's auto-start behave alike (NAV-03, TIME-05).
    func twoFingerSwipe(_ direction: TwoFingerSwipe.Direction) {
        switch (twoFingerSwipeAction, direction) {
        case (.changeFrame, .forward): nextFrameCommand()
        case (.changeFrame, .backward): showPreviousFrame()
        case (.changeSlide, .forward): nextSlideCommand()
        case (.changeSlide, .backward): showPreviousPage()
        case (.nothing, _): return
        }
        // The pinch that ran along may have nudged the zoom, e.g. on the last slide where
        // nothing changes; the swipe started on the whole slide (PRE-03).
        zoom.reset()
    }
}

/// The toolbar's back button (NAV-03), in `PresenterToolbar`. On iPhone and iPad it is a
/// Navigation menu whose tap goes back and that also holds First and Last Slide (NAV-02) and
/// the frame commands (NAV-10), which have no menu bar there (#302, #365).
struct GoBackButton: View {
    let session: PresentationSession
    /// In the bar the button's tap goes back, so it shows the back symbol; in the overflow
    /// menu (iPhone, iPad) it is a submenu of its own and is named for the whole menu.
    var isInBar = true

    var body: some View {
        #if os(iOS)
        Menu {
            Button("Go Back", systemImage: Self.symbol) { session.goBack() }
                .disabled(!session.canGoBack)
            Divider()
            SlideJumpMenuItems(session: session)
            Divider()
            FrameMenuItems(session: session)
            GroupBuildStepsToggle(session: session)
        } label: {
            if isInBar {
                Label("Navigation", systemImage: Self.symbol)
            } else {
                // A submenu of the overflow menu, where the frame commands under "Go Back"
                // made no sense; the branch stands for jumping between slides and frames.
                Label("Navigation", systemImage: "arrow.trianglehead.branch")
            }
        } primaryAction: {
            session.goBack()
        }
        .help(Text("Go back to the previously viewed slide"))
        // The menu stays available when there is nothing to go back to.
        .accessibilityHint(Text("Goes back to the previously viewed slide. The menu has First Slide, Last Slide and the frame commands."))
        // A menu cannot look disabled, so VoiceOver says when there is nothing to go back to.
        .accessibilityValue(session.canGoBack ? Text(verbatim: "") : Text("Nothing to go back to"))
        #else
        Button("Go Back", systemImage: Self.symbol) {
            session.goBack()
        }
        .help(Text("Go back to the previously viewed slide"))
        .disabled(!session.canGoBack)
        #endif
    }

    private static let symbol = "arrow.uturn.backward.circle"
}

private struct PresenterNavigation: ViewModifier {
    let session: PresentationSession

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .contentShape(.rect)
            // The window-wide swipe follows the `.otherSlots` rules: off while the notes are
            // edited, so dragging in the text never changes slides. On the current slide its
            // own recognizers (zoomed drag, touch pointer, drawing canvas) take the touch
            // first, as `SlideGestures` says for `.currentSlide` (NAV-04, #297, PRE-03).
            .gesture(swipe, isEnabled: session.slideGestures(on: .otherSlots).oneFingerDrag == .changeSlide)
            #endif
    }

    #if os(iOS)
    /// A horizontal swipe changes the slide like turning a page: left shows the next slide.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: SlideGestures.swipeDistance)
            .onEnded { value in
                guard let direction = SlideGestures.swipeDirection(dx: value.translation.width, dy: value.translation.height)
                else { return }
                // One of two fingers: the two-finger swipe decides (NAV-10).
                guard !session.touchesHadTwoFingers else { return }
                switch direction {
                // Starts the time like the key: a phone usually has no keyboard (TIME-05).
                case .forward: session.nextSlideCommand()
                case .backward: session.showPreviousPage()
                }
            }
    }
    #endif
}
