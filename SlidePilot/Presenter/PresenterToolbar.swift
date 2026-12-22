import SlidePilotCore
import SwiftUI

/// The presenter's toolbar items in one place, so their order and groups are fixed. Which
/// items show, whether each sits in the bar or the overflow menu, and where the group
/// separators go is decided by `ToolbarRules` (SlidePilotCore); this view only renders it.
/// From leading to trailing:
///
/// - Navigation: the sidebar button and Go Back (the Navigation menu on iPhone and iPad).
/// - The curtain or break status next to the title.
/// - Time: start or stop with a click, more in its menu (`TimeToolbarMenu`).
/// - Live tools: Pointer, Curtain and Draw; on iPhone and iPad Draw and the drawing tools form
///   a group of their own in draw mode, before Time, so a full bar drops Time and the live
///   tools first (DRAW-03).
/// - Mac: the Layout menu, then Start Presentation (End Presentation while it runs), always
///   last.
/// - iPhone, iPad: the external display hint (only while no display is connected), then
///   Layout, Notes, Import and Export, and Settings in one group at the trailing end, or as the
///   last section of the overflow menu; on a large iPhone in landscape in one More menu. Notes has the notes commands that the Mac has in its View and Format
///   menus (#302).
///
/// A compact bar (iPhone in portrait, a narrow iPad window) keeps navigation,
/// the status, Time and Draw; the system moves Time and Draw into the overflow menu too when
/// there is no room (a long title). The curtain stays one tap away: the warning turns it off,
/// a double tap on the current slide toggles it. In draw mode an iPhone in portrait has the
/// drawing tools in the bottom bar (DRAW-12).
struct PresenterToolbar: ToolbarContent {
    let session: PresentationSession
    let rules: ToolbarRules
    @Binding var isSettingTimer: Bool

    var body: some ToolbarContent {
        navigationItems
        statusItems

        if rules.drawingLeads {
            drawingItems
        }
        ToolbarSeparator(rules: rules, group: .time)
        TimeToolbarItems(controller: session, isSettingTimer: $isSettingTimer, rules: rules)

        ToolbarSeparator(rules: rules, group: .liveTools)
        ToolbarItem(placement: rules.placement(.pointer)) {
            PointerToolbarMenu(pointer: session.pointer)
        }
        ToolbarItem(placement: rules.placement(.curtain)) {
            CurtainToolbarMenu(state: Bindable(session).curtainState)
        }
        if !rules.drawingLeads {
            drawingItems
        }

        outputItems
    }

    // The groups below have their own builders: a ToolbarContentBuilder takes at most ten
    // items.

    @ToolbarContentBuilder private var navigationItems: some ToolbarContent {
        #if os(macOS)
        // The system's sidebar button ends up in the overflow menu while the sidebar is
        // closed, so the Mac gets its own at the leading end, like the iPad's.
        if rules.isShown(.navigator) {
            ToolbarItem(placement: .navigation) {
                SidebarButton(session: session)
            }
        }
        #endif
        ToolbarItem(placement: rules.placement(.goBack, inBar: Self.goBackPlacement)) {
            GoBackButton(session: session, isInBar: rules.isInBar(.goBack))
        }
    }

    /// Draw and, while drawing, its tools (DRAW-03).
    @ToolbarContentBuilder private var drawingItems: some ToolbarContent {
        ToolbarSeparator(rules: rules, group: .drawing)
        DrawingToolbar(commands: session.drawingCommands, rules: rules)
    }

    /// The curtain or freeze warning (CUR-02, CUR-05), or the break (CUR-04).
    @ToolbarContentBuilder private var statusItems: some ToolbarContent {
        if session.curtainState.isOn {
            ToolbarItem(placement: HiddenScreenWarning.placement) {
                HiddenScreenWarning(isFrozen: session.curtainState.isFrozen, isCompact: rules.isCompact) {
                    session.curtainState.turnOff()
                }
            }
            // A status first: no glass capsule around it.
            .sharedBackgroundVisibility(.hidden)
        } else {
            BreakToolbarItems(session: session, isCompact: rules.isCompact)
        }
    }

    @ToolbarContentBuilder private var outputItems: some ToolbarContent {
        #if os(macOS)
        if rules.isShown(.layout) {
            ToolbarSeparator(rules: rules, group: .document)
            ToolbarItem(placement: rules.placement(.layout)) {
                PresenterLayoutMenu(session: session)
            }
        }
        ToolbarSeparator(rules: rules, group: .presentation)
        ToolbarItem(placement: rules.placement(.startPresentation)) {
            StartPresentationButton()
        }
        #else
        // How to present on a second screen (#82); the Mac needs no hint, and neither does a
        // device that already presents on one.
        if rules.isShown(.externalDisplay) {
            ToolbarSeparator(rules: rules, group: .externalDisplay)
            ToolbarItem(placement: rules.placement(.externalDisplay)) {
                ExternalDisplayStatusButton(isInBar: rules.isInBar(.externalDisplay))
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
        ToolbarSeparator(rules: rules, group: .document)
        if rules.hasDocumentMenu {
            // Compact height with a regular width (large iPhone in landscape): one menu leaves
            // the bar room for the status and Done.
            ToolbarItem {
                Menu {
                    documentControls
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
        } else if rules.isInBar(.settings) {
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
        if rules.isShown(.layout) {
            PresenterLayoutMenu(session: session)
        }
        if rules.isShown(.notes) {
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
