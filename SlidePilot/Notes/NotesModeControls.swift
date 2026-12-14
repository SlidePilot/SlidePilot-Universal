import SlidePilotCore
import SwiftUI

/// The Notes choice, Share Notes Between Build Steps and Group Build Steps in the View
/// menu, below Show Notes (NOTES-01, NOTES-02, NOTES-14, NAV-10). The Notes choice is off in
/// draw mode (DRAW-05), when the layout commands are off too, and under a sheet.
struct NotesModeMenuItems: View {
    @FocusedValue(\.windowCommands) private var commands

    var body: some View {
        let notesSession = commands?.session(for: .notesChoice)
        NotesSourcePicker(session: notesSession, assignsShortcuts: true)
            .disabled(notesSession == nil)
        FrameNotesMenuItems(session: notesSession)
        // Build steps concern the slides too, not only the notes.
        Divider()
        GroupBuildStepsToggle(session: commands?.session(for: .groupBuildSteps), showsSymbol: false)
    }
}

/// What the notes slot shows, as one choice named Notes (NOTES-01, NOTES-02; product-owner
/// decision 2026-12-03, #302): Text Notes, Embedded Notes (NOTES-15) or the notes half of
/// each PDF page. It replaces the separate Notes Mode and Split Position menus.
struct NotesSourcePicker: View {
    let session: PresentationSession?
    /// Only the menu bar declares ⌥⌘0…5, so the shortcuts exist once.
    var assignsShortcuts = false
    /// In the toolbar's Notes menu the choices are listed right away, not in a submenu
    /// that is called Notes too.
    var isInline = false

    var body: some View {
        if isInline {
            picker.pickerStyle(.inline)
        } else {
            picker.pickerStyle(.menu)
        }
    }

    private var picker: some View {
        Picker(selection: source) {
            // Embedded Notes is left out for a PDF without text annotations, unless it is the
            // choice (NOTES-15): a menu picker on the Mac cannot disable a single choice.
            ForEach(NotesSource.allCases.filter { $0 != .embedded || canShowEmbeddedNotes }, id: \.self) { source in
                if source == .right {
                    Divider()
                }
                Label(source.title, systemImage: source.systemImage)
                    .tag(source)
                    .keyboardShortcut(
                        assignsShortcuts
                            ? KeyboardShortcut(KeyEquivalent(Character("\(source.shortcutDigit)")), modifiers: [.command, .option])
                            : nil
                    )
            }
        } label: {
            // The subtitle shows the choice without opening the submenu, like the slot pickers.
            Label("Notes", systemImage: "note.text")
            Text(source.wrappedValue.title)
        }
    }

    private var canShowEmbeddedNotes: Bool {
        guard let session else { return false }
        return !session.embeddedNotes.isEmpty || session.notesDisplay.showsEmbeddedNotes
    }

    private var source: Binding<NotesSource> {
        Binding {
            session?.notesDisplay.source ?? .text
        } set: {
            session?.setNotesSource($0)
        }
    }
}

extension View {
    /// Shows the right half when the notes slot appears in Split mode without a position
    /// (NOTES-02).
    func notesModeControls(_ session: PresentationSession) -> some View {
        onChange(of: session.layout.isVisible(.notes)) { _, isVisible in
            if isVisible { session.notesSlotDidShow() }
        }
    }
}

extension NotesSource {
    var title: LocalizedStringKey {
        switch self {
        case .text: "Text Notes"
        case .embedded: "Embedded Notes"
        case .right: "Right Half"
        case .left: "Left Half"
        case .bottom: "Bottom Half"
        case .top: "Top Half"
        }
    }

    var systemImage: String {
        switch self {
        case .text: "text.alignleft"
        case .embedded: "doc.text"
        case .right: "rectangle.righthalf.inset.filled"
        case .left: "rectangle.lefthalf.inset.filled"
        case .bottom: "rectangle.bottomhalf.inset.filled"
        case .top: "rectangle.tophalf.inset.filled"
        }
    }
}

#if os(iOS)
/// The Notes menu in the presenter's toolbar on iPhone and iPad, next to Layout
/// (product-owner decision 2026-12-03, #302): the Notes choice, Share Notes Between Build
/// Steps and the notes' text size, which the menu bar has in View and Format. Hidden in draw
/// mode like Layout (DRAW-05); `PresenterToolbar` places it.
struct NotesToolbarMenu: View {
    let session: PresentationSession

    var body: some View {
        Menu {
            NotesSourcePicker(session: session, isInline: true)
            Divider()
            FrameNotesMenuItems(session: session)
            Section("Text Size") {
                // All pages of the document, also while not editing (NOTES-05).
                Button("Bigger", systemImage: "textformat.size.larger") { changeFontSize(by: 1) }
                Button("Smaller", systemImage: "textformat.size.smaller") { changeFontSize(by: -1) }
            }
            // Only text notes have a text size.
            .disabled(!session.notes.isAvailable || !session.showsTextNotes)
            // Several steps in a row without opening the menu again.
            .menuActionDismissBehavior(.disabled)
        } label: {
            Label("Notes", systemImage: "note.text")
        }
        .help(Text("Choose what the notes show and their text size"))
    }

    private func changeFontSize(by delta: CGFloat) {
        session.notes.changeFontSize(by: delta, onPage: session.currentPage)
    }
}
#endif
