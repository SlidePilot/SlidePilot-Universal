import SlidePilotCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Show Pointer (**C**) and Pointer Appearance (**⌘1…⌘7**) in the Tools menu (PTR-01,
/// PTR-02). The custom pointer's editor is in Settings ▸ Pointer (PTR-04).
struct PointerMenuItems: View {
    @FocusedValue(\.slideNavigation) private var session
    // `nil` while the Set Timer sheet is open, so typing C there does not toggle the
    // pointer (the same rule as the curtain's B and W).
    @FocusedValue(\.presenterTimer) private var timer

    var body: some View {
        let session = timer == nil ? nil : session
        ShowPointerToggle(pointer: session?.pointer)
            .plainKeyShortcut("c")
        PointerAppearancePicker(pointer: session?.pointer, hasShortcuts: true)
            .pickerStyle(.menu)
    }
}

/// The pointer's toolbar item in the presenter, like the Curtain item (#302): a click or tap
/// shows or hides the pointer, the menu chooses its appearance. On iPad the menu also has
/// Show Pointer, because in the overflow menu it is a submenu and a tap only opens it, and
/// says how to point by touch (PTR-01). An iPhone has no hover pointing (no trackpad, mouse or
/// Pencil), so there Show Pointer would do nothing: a tap opens the menu.
struct PointerToolbarMenu: View {
    let pointer: PointerState

    var body: some View {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone {
            Menu {
                // A section header or the picker's title would be dropped: a menu with only an
                // inline picker shows neither. Text in a menu is a row that cannot be chosen.
                Section {
                    Text("Tap the slide twice, then hold and drag to point.")
                }
                appearancePicker
            } label: {
                Label("Pointer", systemImage: "cursorarrow")
            }
            .help(Text("Choose the pointer’s appearance"))
        } else {
            showingMenu
        }
        #else
        showingMenu
        #endif
    }

    private var showingMenu: some View {
        Menu {
            #if os(iOS)
            Section {
                ShowPointerToggle(pointer: pointer)
            } header: {
                Text("Tap the slide twice, then hold and drag to point. Show Pointer is for a trackpad, mouse or Apple Pencil.")
            }
            #endif
            appearancePicker
        } label: {
            Label("Pointer", systemImage: pointer.isShown ? "cursorarrow.rays" : "cursorarrow")
        } primaryAction: {
            pointer.isShown.toggle()
        }
        .help(helpText)
        // VoiceOver on iOS does not read the help text: the hint says what a tap does.
        .accessibilityHint(helpText)
        // The icon alone tells sighted users whether the pointer is shown.
        .accessibilityValue(pointer.isShown ? Text("On") : Text("Off"))
    }

    private var appearancePicker: some View {
        PointerAppearancePicker(pointer: pointer, hasShortcuts: false)
            .pickerStyle(.inline)
            .labelsHidden()
    }

    private var helpText: Text {
        pointer.isShown
            ? Text("Hide the pointer on the presentation. The menu chooses its appearance.")
            : Text("Show the pointer on the presentation. The menu chooses its appearance.")
    }
}

private struct ShowPointerToggle: View {
    let pointer: PointerState?

    var body: some View {
        Toggle(isOn: Binding { pointer?.isShown ?? false } set: { pointer?.isShown = $0 }) {
            Label("Show Pointer", systemImage: "cursorarrow.rays")
        }
        .disabled(pointer == nil)
    }
}

private struct PointerAppearancePicker: View {
    let pointer: PointerState?
    /// Only the menu bar shows the ⌘ shortcuts; a second set in the toolbar would clash.
    let hasShortcuts: Bool

    var body: some View {
        Picker(selection: Binding { pointer?.appearance ?? .cursor } set: { pointer?.appearance = $0 }) {
            ForEach(PointerAppearance.allCases, id: \.self) { appearance in
                if appearance == .individual {
                    Divider()
                }
                Label(appearance.title, systemImage: appearance.systemImage)
                    .tag(appearance)
                    .modifier(DigitShortcut(digit: hasShortcuts ? appearance.shortcutDigit : nil))
            }
        } label: {
            Label("Pointer Appearance", systemImage: "paintbrush.pointed")
        }
        .disabled(pointer == nil)
    }
}

private struct DigitShortcut: ViewModifier {
    let digit: Int?

    func body(content: Content) -> some View {
        if let digit, let character = String(digit).first {
            content.keyboardShortcut(KeyEquivalent(character), modifiers: .command)
        } else {
            content
        }
    }
}

extension PointerAppearance {
    /// The menu titles. The stored value of Custom stays `individual` (companion files,
    /// remote messages), only the title changed (#302).
    var title: LocalizedStringKey {
        switch self {
        case .cursor: "Cursor"
        case .hand: "Hand"
        case .dot: "Dot"
        case .circle: "Circle"
        case .targetBlack: "Target Black"
        case .targetRed: "Target Red"
        case .individual: "Pointer.Custom"
        }
    }

    var systemImage: String {
        switch self {
        case .cursor: "cursorarrow"
        case .hand: "hand.point.up.left"
        case .dot: "circle.fill"
        case .circle: "circle"
        case .targetBlack, .targetRed: "scope"
        case .individual: "slider.horizontal.3"
        }
    }
}
