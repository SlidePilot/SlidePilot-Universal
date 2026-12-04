import SlidePilotCore
import SwiftUI

/// The page and search field above the thumbnails, with the list and grid switch (LAY-11),
/// and the number of matches below it while searching (#169).
///
/// Custom UI against ADR 0010, justified: a plain text field on both platforms instead of
/// the system search field, because the Mac sidebar's search field selects its text on
/// Return instead of submitting it (Return must jump to a page and step through matches),
/// and the iPad column bar that would hold `searchable` is hidden. So the magnifying glass
/// and the clear button that a search field has are added here; Esc clears a search like
/// in a search field. Whether to switch to the system field is open in #344.
struct PageNumberField: ViewModifier {
    @Binding var text: String
    @Binding var selection: TextSelection?
    var isFocused: FocusState<Bool>.Binding
    /// Whether the switch offers the contents (LAY-12).
    let hasOutline: Bool
    /// The number of matches of a search that found any.
    let count: Int?
    /// VoiceOver's value of the field during a search.
    let status: Text?
    /// Closes the navigator from a sheet without a drag indicator; `nil` for no button.
    let onClose: (() -> Void)?
    let onSubmit: () -> Void
    /// Esc: `false` if the navigator leaves it to others (`PresentationSession.navigatorEscape`).
    let onEscape: () -> Bool
    /// Down (`true`) or up highlights the next or previous match; `false` if there is no search.
    let onStep: (_ forward: Bool) -> Bool

    func body(content: Content) -> some View {
        // Above the thumbnails, not over them: the thumbnails never scroll under the field.
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    field
                        .modifier(NavigatorStyleSwitch(hasOutline: hasOutline))
                    // Next to the field: the sheet has no bar of its own (see `compactView`).
                    if let onClose {
                        Button(role: .close, action: onClose)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                            // A finger's hit area on the iPhone in landscape.
                            .controlSize(.large)
                            .accessibilityLabel(Text("Close Navigator"))
                            .help(Text("Close Navigator"))
                    }
                }
                if let count {
                    Text("\(count) matches")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(SlideNavigator.margin)
            content
        }
    }

    private var field: some View {
        // A capsule of Liquid Glass like the system's search fields in bars; a search
        // field itself is not used (see above).
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            // The prompt is short so it fits the default sidebar width in every language;
            // the label and hint tell VoiceOver that a page number works too.
            TextField("Page or Search", text: $text, selection: $selection, prompt: Text("Search"))
            .textFieldStyle(.plain)
            // The plain style shows the label nowhere, and the Mac does not pass it on to
            // VoiceOver, which then reads only the prompt.
            .accessibilityLabel(Text("Page or Search"))
            // The query and, during a search, what it found, as a search field reads them.
            .accessibilityValue(status.map { Text("\(Text(verbatim: text)), \($0)") } ?? Text(verbatim: text))
            .accessibilityHint(Text("Goes to a page number or searches the text of the slides."))
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .submitLabel(.go)
            #endif
            .focused(isFocused)
            .onSubmit(onSubmit)
            // Esc clears a search and closes the navigator also while typing; SwiftUI offers it
            // here before `navigatorEscapeKey`, which follows the same rule.
            .onKeyPress(.escape) { onEscape() ? .handled : .ignored }
            .onKeyPress(.downArrow) { onStep(true) ? .handled : .ignored }
            .onKeyPress(.upArrow) { onStep(false) ? .handled : .ignored }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Label("Clear Text", systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                        // The capsule's height and its trailing end take the tap, not only the
                        // small symbol.
                        .padding(.vertical, 8)
                        .padding(.horizontal, 12)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.vertical, -8)
                .padding(.trailing, -12)
                .foregroundStyle(.secondary)
                .help(Text("Clear Text"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// When the page field takes or gives up the keyboard (LAY-06).
struct NavigatorFieldFocus: ViewModifier {
    let session: PresentationSession
    var isFocused: FocusState<Bool>.Binding
    @Binding var selection: TextSelection?
    /// Return on a search takes the keyboard back into the field (iPad, hardware keyboard).
    let focusRequests: Int

    func body(content: Content) -> some View {
        content
            #if os(macOS)
            // The page field takes the keyboard whenever the navigator opens, so a page number
            // can be typed right after O. Not on iPad, where it would bring up the on-screen
            // keyboard.
            .task(id: session.isNavigatorDisplayed) {
                guard session.isNavigatorDisplayed else { return }
                // Focus can only move once the field is in the window.
                await Task.yield()
                isFocused.wrappedValue = true
            }
            #else
            // A closed iPad sidebar stays in the window: its field must give up the keyboard,
            // or it keeps the arrow keys while it is hidden (LAY-06). On the Mac AppKit would
            // hand it to the next text view, the notes; the window takes the slide keys there.
            .onChange(of: session.isNavigatorDisplayed) { _, isDisplayed in
                if !isDisplayed {
                    isFocused.wrappedValue = false
                }
            }
            #endif
            // Search Slides (⌘F) puts the keyboard into the field, on iPad too, and selects its
            // text like a find field, so the next word replaces it.
            .task(id: session.navigatorSearch.isFocusRequested) {
                guard session.navigatorSearch.isFocusRequested else { return }
                await Task.yield()
                isFocused.wrappedValue = true
                let text = session.navigatorSearch.field.text
                selection = TextSelection(range: text.startIndex..<text.endIndex)
                session.navigatorSearch.isFocusRequested = false
            }
            #if os(iOS)
            // After the field has given up the keyboard on Return.
            .task(id: focusRequests) {
                guard focusRequests > 0 else { return }
                await Task.yield()
                guard !Task.isCancelled, session.isNavigatorDisplayed, !session.drawing.isActive else { return }
                isFocused.wrappedValue = true
            }
            #endif
    }
}
