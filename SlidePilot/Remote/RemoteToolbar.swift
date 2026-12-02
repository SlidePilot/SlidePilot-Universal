import SlidePilotCore
import SwiftUI

/// The remote's toolbar items (REM-07), in the order and groups of the presenter's
/// (`PresenterToolbar`), with fewer items. From leading to trailing:
///
/// - The Screen is hidden warning while the host shows a curtain (CUR-02).
/// - Time: the presenter's Time item (TIME-09), only while the host sends its time.
/// - Curtain (CUR-01).
/// - Layout: arrangement and slot contents (LAY-01, LAY-04); the notes mode stays with the
///   host. On iPhone and iPad it is the trailing group or, in compact sizes, the overflow
///   menu, like the presenter's Layout.
///
/// Slide changes have no buttons: swipes, keys and VoiceOver change slides.
struct RemoteToolbar: ToolbarContent {
    let control: RemoteControl
    let layout: PresenterLayoutModel
    /// The host's curtain; changes are sent to the host.
    @Binding var curtain: CurtainState
    let focus: PresenterToolbarFocus
    @Binding var isSettingTimer: Bool

    var body: some ToolbarContent {
        if curtain.shown.isShown {
            ToolbarItem(placement: HiddenScreenWarning.placement) {
                HiddenScreenWarning { curtain.shown = .none }
            }
            // A status first: no glass capsule around it.
            .sharedBackgroundVisibility(.hidden)
        }

        if control.timer != nil {
            TimeToolbarItems(controller: control, isSettingTimer: $isSettingTimer, focus: focus)
            if focus.isInBar() {
                ToolbarSpacer(.fixed)
            }
        }

        ToolbarItem(placement: focus.placement()) {
            CurtainToolbarMenu(state: $curtain)
        }

        if focus.isInBar(isLessImportant: true) {
            ToolbarSpacer(.fixed)
            ToolbarItem {
                RemoteLayoutMenu(layout: layout)
            }
        } else {
            ToolbarItemGroup(placement: .secondaryAction) {
                // A section draws a separator above it in the overflow menu, like the
                // presenter's.
                Section {
                    RemoteLayoutMenu(layout: layout)
                }
            }
        }
    }
}

/// The Layout menu of the remote: the presenter's arrangement and slot pickers
/// (`ArrangementMenuContent`), without the notes mode, which belongs to the host.
private struct RemoteLayoutMenu: View {
    let layout: PresenterLayoutModel

    var body: some View {
        Menu {
            ArrangementMenuContent(layout: layout)
        } label: {
            Label("Layout", systemImage: "rectangle.3.group")
        }
        .help(Text("Layout"))
    }
}
