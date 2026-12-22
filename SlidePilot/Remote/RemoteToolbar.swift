import SlidePilotCore
import SlidePilotRemoteProtocol
import SwiftUI

/// The remote's toolbar items (REM-07), in the order and groups of the presenter's
/// (`PresenterToolbar`), with fewer items. `ToolbarRules` keeps them all in the bar, also in a
/// compact bar (with so few items there is room); only the Time item's style follows the bar
/// size. In draw mode they make room for the drawing tools as in the presenter. From leading to
/// trailing:
///
/// - The Screen is hidden warning while the host shows a curtain (CUR-02), or Screen is
///   frozen while it is frozen (CUR-05).
/// - Time: the presenter's Time item (TIME-09), only while the host sends its time.
/// - Curtain (CUR-01).
/// - Draw and its tools (REM-08), only while the host sends its drawing.
/// - Layout: arrangement and slot contents (LAY-01, LAY-04); the notes mode stays with the
///   host.
///
/// Slide changes have no buttons: swipes, keys and VoiceOver change slides.
struct RemoteToolbar: ToolbarContent {
    let control: RemoteControl
    let drawing: DrawingCommands
    let layout: PresenterLayoutModel
    /// The host's curtain; changes are sent to the host.
    @Binding var curtain: CurtainState
    let rules: ToolbarRules
    @Binding var isSettingTimer: Bool

    var body: some ToolbarContent {
        if curtain.isOn {
            ToolbarItem(placement: HiddenScreenWarning.placement) {
                HiddenScreenWarning(isFrozen: curtain.isFrozen, isCompact: rules.isCompact) { curtain.turnOff() }
            }
            // A status first: no glass capsule around it.
            .sharedBackgroundVisibility(.hidden)
        }

        if rules.drawingLeads {
            drawingItems
        }

        if rules.isShown(.time) {
            ToolbarSeparator(rules: rules, group: .time)
            TimeToolbarItems(controller: control, isSettingTimer: $isSettingTimer, rules: rules)
        }

        ToolbarSeparator(rules: rules, group: .liveTools)
        ToolbarItem(placement: rules.placement(.curtain)) {
            CurtainToolbarMenu(state: $curtain)
        }
        if !rules.drawingLeads {
            drawingItems
        }

        if rules.isShown(.layout) {
            ToolbarSeparator(rules: rules, group: .document)
            ToolbarItem(placement: rules.placement(.layout)) {
                RemoteLayoutMenu(layout: layout)
            }
        }
    }

    /// Draw and, while drawing, its tools (REM-08); a host older than 2.3 offers none.
    @ToolbarContentBuilder private var drawingItems: some ToolbarContent {
        if rules.isShown(.draw) {
            ToolbarSeparator(rules: rules, group: .drawing)
            DrawingToolbar(commands: drawing, rules: rules)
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
