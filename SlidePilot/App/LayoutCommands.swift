import SlidePilotCore
import SwiftUI

extension FocusedValues {
    /// The presenter layout of the focused document window (LAY-01, LAY-02).
    @Entry var presenterLayout: PresenterLayoutModel?
}

/// The View menu's own items (product-owner decision 2026-12-03, #302): the navigator and
/// its search (LAY-06, #169), then the arrangement, slot toggles, the Notes choice and the
/// build step commands (LAY-01, LAY-02, LAY-04, NOTES-01, NOTES-14, NAV-10), with the
/// plain-key shortcuts O, A, P and N.
struct LayoutCommands: Commands {
    var body: some Commands {
        CommandGroup(before: .toolbar) {
            NavigatorMenuItems()
            NavigatorSearchMenuItems()
            Divider()
            LayoutMenuItems()
            Divider()
        }
    }
}

private struct LayoutMenuItems: View {
    @FocusedValue(\.presenterLayout) private var presenterLayout
    @FocusedValue(\.windowCommands) private var commands

    var body: some View {
        // Off in draw mode, which locks the layout (DRAW-05), and under a sheet.
        let layout = isEnabled(.arrangement) ? presenterLayout : nil
        let slotLayout = isEnabled(.slotToggles) ? presenterLayout : nil
        Menu {
            ArrangementMenuContent(layout: layout)
        } label: {
            Label("Arrangement", systemImage: (presenterLayout?.arrangement ?? .double).systemImage)
        }
        .disabled(layout == nil)
        SlotToggle(layout: slotLayout, slot: .current)
            .plainKeyShortcut("a")
        SlotToggle(layout: slotLayout, slot: .next)
            .plainKeyShortcut("p")
        SlotToggle(layout: slotLayout, slot: .notes)
            .plainKeyShortcut("n")
        // The notes commands form a section of their own, apart from the layout.
        Divider()
        NotesModeMenuItems()
    }

    private func isEnabled(_ command: CommandRules.Command) -> Bool {
        commands?.isEnabled(command) == true
    }
}

/// The Layout menu in the presenter's toolbar: the arrangement and the slot contents, like
/// the remote's Layout menu (LAY-01, LAY-04, #302). The slot toggles stay in the View menu
/// only, since next to this menu they made the toolbar confusing; the menu still reaches
/// every layout. On iPhone and iPad the notes commands have a menu of their own
/// (`NotesToolbarMenu`).
struct PresenterLayoutMenu: View {
    let session: PresentationSession

    var body: some View {
        Menu {
            ArrangementMenuContent(layout: session.layout)
        } label: {
            // The remote's Layout button uses the same symbol (REM-07).
            Label("Layout", systemImage: "rectangle.3.group")
        }
        .help(Text("Layout"))
    }
}

/// The arrangement and, for each visible slot, which slide it shows (LAY-01, LAY-04): in
/// View ▸ Arrangement and in the Layout menus of the presenter and the remote (REM-07).
struct ArrangementMenuContent: View {
    let layout: PresenterLayoutModel?

    var body: some View {
        ArrangementPicker(layout: layout)
            .pickerStyle(.inline)
        if let layout {
            Divider()
            ForEach(layout.arrangement.slotIndicesInVisualOrder, id: \.self) { index in
                SlotContentPicker(layout: layout, index: index)
                    .pickerStyle(.menu)
            }
        }
    }
}

/// Chooses the slide shown in one slot. Choosing a slide shown elsewhere swaps the two;
/// choosing a hidden one hides the slide that was there, like dropping a slide symbol on a
/// slot in the old layout editor (LAY-04).
private struct SlotContentPicker: View {
    let layout: PresenterLayoutModel
    let index: Int

    var body: some View {
        if let place = layout.arrangement.place(ofSlotAt: index, stacked: layout.isStacked) {
            Picker(selection: selection) {
                ForEach(PresenterSlot.allCases, id: \.self) { slot in
                    Label(slot.contentTitle, systemImage: slot.systemImage)
                        .tag(slot)
                }
            } label: {
                // The subtitle shows the slot's slide without opening the submenu.
                Text(place.title)
                Text(layout.layout.slots[index].contentTitle)
            }
        }
    }

    private var selection: Binding<PresenterSlot> {
        Binding {
            layout.layout.slots[index]
        } set: {
            layout.setSlot($0, at: index)
        }
    }
}

/// Chooses single, double, triple left or triple right (LAY-01).
private struct ArrangementPicker: View {
    let layout: PresenterLayoutModel?

    var body: some View {
        Picker(selection: selection) {
            ForEach(PresenterArrangement.allCases, id: \.self) { arrangement in
                Label(arrangement.title(stacked: layout?.isStacked == true), systemImage: arrangement.systemImage)
                    .tag(arrangement)
            }
        } label: {
            Label("Arrangement", systemImage: (layout?.arrangement ?? .double).systemImage)
        }
        .disabled(layout == nil)
    }

    private var selection: Binding<PresenterArrangement> {
        Binding {
            layout?.arrangement ?? .double
        } set: {
            layout?.setArrangement($0)
        }
    }
}

/// Shows or hides one slot (LAY-02).
private struct SlotToggle: View {
    let layout: PresenterLayoutModel?
    let slot: PresenterSlot

    var body: some View {
        Toggle(isOn: isOn) {
            Label(slot.title, systemImage: slot.systemImage)
        }
        .disabled(layout == nil)
    }

    private var isOn: Binding<Bool> {
        Binding {
            layout?.isVisible(slot) ?? false
        } set: {
            layout?.setVisible(slot, $0)
        }
    }
}

extension PresenterArrangement {
    /// While the window stacks the columns (iPad portrait), the large slot of a triple
    /// arrangement is on top or at the bottom, so the title says so, like the slot pickers.
    func title(stacked: Bool) -> LocalizedStringKey {
        switch (self, stacked) {
        case (.single, _): "Single Slide"
        case (.double, _): "Two Slides"
        case (.tripleLeft, false): "Three Slides, Large Left"
        case (.tripleRight, false): "Three Slides, Large Right"
        case (.tripleLeft, true): "Three Slides, Large Top"
        case (.tripleRight, true): "Three Slides, Large Bottom"
        }
    }

    var systemImage: String {
        switch self {
        case .single: "rectangle"
        case .double: "rectangle.split.2x1"
        // The large slot is drawn on its side; slides do not mirror for right-to-left.
        case .tripleLeft: "sidebar.squares.right"
        case .tripleRight: "sidebar.squares.left"
        }
    }
}

extension PresenterSlot {
    /// The menu titles.
    var title: LocalizedStringKey {
        switch self {
        case .current: "Show Current Slide"
        case .next: "Preview Next Slide"
        case .notes: "Show Notes"
        }
    }

    /// What the slot shows, for the slot pickers (LAY-04).
    var contentTitle: LocalizedStringKey {
        switch self {
        case .current: "Current Slide"
        case .next: "Next Slide"
        case .notes: "Notes"
        }
    }

    var systemImage: String {
        switch self {
        case .current: "rectangle.inset.filled"
        case .next: "rectangle.righthalf.inset.filled.arrow.right"
        case .notes: "note.text"
        }
    }
}

extension PresenterSlotPlace {
    /// The slot's place in the window, as the slot picker's title (LAY-04).
    var title: LocalizedStringKey {
        switch self {
        case .whole: "Slide"
        case .left: "Left"
        case .right: "Right"
        case .top: "Top"
        case .bottom: "Bottom"
        case .topLeft: "Top Left"
        case .topRight: "Top Right"
        case .bottomLeft: "Bottom Left"
        case .bottomRight: "Bottom Right"
        }
    }
}

extension UserDefaultsPresenterLayoutStore {
    /// The app's last-used layout (LAY-05). Tests inject their own store.
    static let app = UserDefaultsPresenterLayoutStore(defaults: .standard)
}

extension View {
    /// The layout of this window for the View menu's layout commands. The command rules turn
    /// them off in draw mode (DRAW-05); the toolbar's Layout menu is hidden then too
    /// (`PresenterToolbar`).
    func presenterLayoutControls(_ layout: PresenterLayoutModel) -> some View {
        focusedSceneValue(\.presenterLayout, layout)
    }
}
