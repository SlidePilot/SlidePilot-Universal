import SlidePilotCore
import SwiftUI

/// The presenter's toolbar items in one place, so their order and groups are fixed.
/// From leading to trailing:
///
/// - Navigation: the sidebar button and Go Back.
/// - Time: start or stop with a click, more in its menu (`TimeToolbarMenu`).
/// - Live tools: Pointer, Curtain and Draw, with the drawing tools in draw mode.
/// - Mac: the Layout menu (arrangement, slot contents), then Start Presentation (End
///   Presentation while it runs), always last.
/// - iPhone, iPad: the external display hint (only while no display is connected), then
///   Layout, Notes, Import and Export, and Settings in one group at the trailing end or, in
///   compact sizes, as the last section of the overflow menu. Notes has the notes commands
///   that the Mac has in its View and Format menus (#302).
///
/// Layout and Notes are hidden in draw mode (DRAW-05).
///
/// Fixed spacers separate the groups (the system draws the glass capsules). In compact sizes
/// Go Back, Pointer, Curtain, the external display status and the document items always live
/// in the overflow menu, so besides navigation and the title the bar keeps only the curtain or
/// break status, Time and Draw (`PresenterToolbarFocus`). Time and Draw show where there is
/// room; the system moves them into the overflow menu otherwise (a long title, portrait
/// iPhone). The curtain stays one tap away: the warning turns it off, a double tap on the
/// current slide toggles it.
struct PresenterToolbar: ToolbarContent {
    let session: PresentationSession
    let focus: PresenterToolbarFocus
    @Binding var isSettingTimer: Bool
    #if os(iOS)
    @Environment(ExternalDisplayStatus.self) private var externalDisplay
    #endif

    var body: some ToolbarContent {
        navigationItems

        if session.curtain.isShown || session.curtainState.isFrozen {
            ToolbarItem(placement: HiddenScreenWarning.placement) {
                HiddenScreenWarning(isFrozen: session.curtainState.isFrozen) {
                    session.curtainState.isFrozen = false
                    session.curtain = .none
                }
            }
            // A status first: no glass capsule around it.
            .sharedBackgroundVisibility(.hidden)
        } else {
            BreakToolbarItems(session: session, isCompact: focus != .none)
        }

        TimeToolbarItems(controller: session, isSettingTimer: $isSettingTimer, focus: focus)
        if focus.isInBar() {
            ToolbarSpacer(.fixed)
        }

        ToolbarItem(placement: focus.placement(isLessImportant: true)) {
            PointerToolbarMenu(pointer: session.pointer)
        }
        // In the overflow menu in compact sizes: had it stayed, a long title or the warning that
        // appears with it would push it there anyway, and the bar would change with the state.
        ToolbarItem(placement: focus.placement(isLessImportant: true)) {
            CurtainToolbarMenu(state: Bindable(session).curtainState)
        }
        #if os(iOS)
        // In draw mode Draw and its tools form a group of their own; Draw goes back next to
        // Curtain (regular sizes) when drawing ends (DRAW-03).
        if session.drawing.isActive && focus.isInBar() {
            ToolbarSpacer(.fixed)
        }
        #endif
        // The drawing tools are the focused task's own items while drawing; while the notes
        // are edited in a compact bar, Draw makes room for Done (#152).
        DrawingToolbar(
            session: session,
            placement: focus == .notes ? focus.placement() : .automatic,
            isCompact: focus != .none
        )

        outputItems
    }

    // The groups below have their own builders: a ToolbarContentBuilder takes at most ten
    // items.

    @ToolbarContentBuilder private var navigationItems: some ToolbarContent {
        #if os(macOS)
        // The system's sidebar button ends up in the overflow menu while the sidebar is
        // closed, so the Mac gets its own at the leading end, like the iPad's.
        // Layout changes are locked in draw mode (DRAW-05).
        if !session.drawing.isActive {
            ToolbarItem(placement: .navigation) {
                SidebarButton(session: session)
            }
        }
        #endif
        ToolbarItem(placement: focus.placement(Self.goBackPlacement, isLessImportant: true)) {
            GoBackButton(session: session, isInBar: focus.isInBar(isLessImportant: true))
        }
    }

    @ToolbarContentBuilder private var outputItems: some ToolbarContent {
        #if os(macOS)
        // Layout next to Start Presentation, which stays last. Layout changes are locked
        // in draw mode (DRAW-05).
        if !session.drawing.isActive {
            ToolbarSpacer(.fixed)
            ToolbarItem {
                PresenterLayoutMenu(session: session)
            }
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            StartPresentationButton()
        }
        #else
        // How to present on a second screen (#82); the Mac needs no hint, and neither does a
        // device that already presents on one.
        if !externalDisplay.isConnected {
            if focus.isInBar(isLessImportant: true) {
                ToolbarSpacer(.fixed)
            }
            ToolbarItem(placement: focus.placement(isLessImportant: true)) {
                ExternalDisplayStatusButton()
            }
        }
        documentItems
        #endif
    }

    #if os(iOS)
    /// Layout, Notes, Import and Export, then Settings (#302): one group at the trailing
    /// edge, or the last section of the overflow menu. `.secondaryAction` would put them in
    /// the middle of the iPad's bar.
    @ToolbarContentBuilder private var documentItems: some ToolbarContent {
        if focus.isInBar(isLessImportant: true) {
            ToolbarSpacer(.fixed)
            ToolbarItemGroup {
                documentControls
            }
        } else {
            ToolbarItemGroup(placement: .secondaryAction) {
                // A section draws a separator above these items in the overflow menu.
                Section {
                    documentControls
                }
            }
        }
    }

    @ViewBuilder private var documentControls: some View {
        // Layout changes are locked in draw mode (DRAW-05).
        if !session.drawing.isActive {
            PresenterLayoutMenu(session: session)
            NotesToolbarMenu(session: session)
        }
        // Notes, drawings and .slidepilot import and export (NOTES-06, DRAW-10, NOTES-11).
        FileTransferMenu()
        // The Mac has the Settings window instead (SET-01).
        SettingsToolbarButton()
    }
    #endif

    #if os(macOS)
    private static let goBackPlacement = ToolbarItemPlacement.navigation
    #else
    // `.navigation` puts it at the trailing end of the iPad's document bar, next to the
    // display status; leading keeps it with the sidebar button and the title.
    private static let goBackPlacement = ToolbarItemPlacement.topBarLeading
    #endif
}

#if os(macOS)
/// Shows or hides the slide navigator (LAY-06), like the system's sidebar button.
private struct SidebarButton: View {
    let session: PresentationSession

    var body: some View {
        Button(
            session.isNavigatorDisplayed ? "Hide Navigator" : "Show Navigator",
            systemImage: "sidebar.left"
        ) {
            session.isNavigatorDisplayed.toggle()
        }
        .help(Text(session.isNavigatorDisplayed ? "Hide the slide navigator" : "Show the slide navigator"))
    }
}

/// Starts the presentation in full screen or ends it (DOC-05). A toggle, so the bar shows
/// whether the presentation runs; its label stays the same, so VoiceOver reads the state
/// once ("Presentation, selected"). The menu item's title changes instead.
private struct StartPresentationButton: View {
    @Environment(\.startPresentation) private var startPresentation

    var body: some View {
        let isPresenting = startPresentation?.isPresenting == true
        Toggle(isOn: Binding { isPresenting } set: { _ in startPresentation?() }) {
            Label("Presentation", systemImage: "play.rectangle")
        }
        .toggleStyle(.button)
        .help(isPresenting ? Text("End the presentation") : Text("Show the presentation in full screen"))
        .disabled(startPresentation == nil)
    }
}
#endif
