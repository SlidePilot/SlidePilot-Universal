import SlidePilotCore
import SwiftUI

/// The PDF's outline in the navigator (LAY-12), like the table of contents in Skim's and
/// Preview's sidebar. The current entry is selected and the entries it is nested in open as
/// the slides change; at first only the top level shows. Opened entries stay open while the
/// document is open. Choosing an entry jumps to its page.
struct NavigatorOutline: View {
    let session: PresentationSession
    let outline: DocumentOutline
    let choose: (Int) -> Void

    /// The entry to scroll to; a new request also scrolls to the same entry again.
    @State private var scrollRequest: ScrollRequest?

    var body: some View {
        @Bindable var session = session
        let path = outline.path(toCurrentEntryOnPage: session.currentPage)
        ScrollViewReader { proxy in
            // The selection only shows the current entry; there is none of its own, so the
            // arrow keys keep changing slides like in the list and the grid.
            List(selection: selection(current: path.last)) {
                ForEach(outline.entries) { entry in
                    OutlineEntryRow(
                        entry: entry,
                        currentID: path.last,
                        expanded: $session.expandedOutlineEntries,
                        number: number(ofPage:),
                        choose: choose
                    )
                }
            }
            .listStyle(.sidebar)
            // Like the thumbnails: the sidebar's or the sheet's own background.
            .scrollContentBackground(.hidden)
            // A chosen entry would give the list the keyboard, whose arrow keys move its
            // focus; the slides keep it and change slides, like after a thumbnail (NAV-01).
            .focusable(false)
            .onChange(of: path, initial: true) { _, path in
                show(path)
            }
            // A recompiled PDF numbers its entries anew (DOC-08).
            .onChange(of: outline) {
                session.expandedOutlineEntries = Set(path.dropLast())
                show(path)
            }
            // A closed sidebar does not scroll; show the current entry when it opens again.
            .onChange(of: session.isNavigatorDisplayed) { _, isDisplayed in
                guard isDisplayed else { return }
                show(path)
            }
            // Cancelled by the next request and when the contents go away.
            .task(id: scrollRequest) {
                guard let scrollRequest else { return }
                // Once the opened entries are in the list.
                await Task.yield()
                proxy.scrollTo(scrollRequest.entry)
            }
        }
    }

    /// Opens the entries the current one is nested in and scrolls to it. Entries opened by hand
    /// stay open.
    private func show(_ path: [OutlineEntry.ID]) {
        session.expandedOutlineEntries.formUnion(path.dropLast())
        guard let current = path.last else { return }
        scrollRequest = ScrollRequest(entry: current, number: (scrollRequest?.number ?? 0) + 1)
    }

    private func selection(current: OutlineEntry.ID?) -> Binding<OutlineEntry.ID?> {
        Binding {
            current
        } set: { id in
            // A click that selects the row instead of pressing its button.
            guard let page = id.flatMap(outline.entry(withID:))?.page else { return }
            choose(page)
        }
    }

    /// The number the list and the grid show, without the build step: an entry stands for a slide.
    private func number(ofPage page: Int) -> String {
        session.pageLabels?.label(ofPage: page) ?? (page + 1).formatted()
    }
}

private struct ScrollRequest: Equatable {
    let entry: OutlineEntry.ID
    let number: Int
}

/// An entry with its children, which open and close with a disclosure triangle.
private struct OutlineEntryRow: View {
    let entry: OutlineEntry
    let currentID: OutlineEntry.ID?
    @Binding var expanded: Set<OutlineEntry.ID>
    let number: (Int) -> String
    let choose: (Int) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if entry.children.isEmpty {
            label
        } else {
            DisclosureGroup(isExpanded: isExpanded) {
                ForEach(entry.children) { child in
                    OutlineEntryRow(
                        entry: child,
                        currentID: currentID,
                        expanded: $expanded,
                        number: number,
                        choose: choose
                    )
                }
            } label: {
                label
            }
        }
    }

    private var isExpanded: Binding<Bool> {
        Binding {
            expanded.contains(entry.id)
        } set: { isExpanded in
            if isExpanded {
                expanded.insert(entry.id)
            } else {
                expanded.remove(entry.id)
            }
        }
    }

    private var isCurrent: Bool { entry.id == currentID }

    private var title: Text {
        entry.title.isEmpty ? Text("Untitled") : Text(verbatim: entry.title)
    }

    /// An entry without a page in this PDF (e.g. a heading only, or a link elsewhere) is
    /// shown for its children but cannot be chosen.
    @ViewBuilder private var label: some View {
        if let page = entry.page {
            Button {
                choose(page)
            } label: {
                // At the accessibility sizes the number goes below the title, like in the
                // thumbnails: next to it and the disclosure triangle, a title in a narrow
                // sidebar breaks into single letters.
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                layout {
                    title
                    if !dynamicTypeSize.isAccessibilitySize {
                        Spacer(minLength: 8)
                    }
                    // The title wraps; the number is never cut off.
                    Text(number(page))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .tag(entry.id)
            .id(entry.id)
            .accessibilityLabel(Text("\(entry.title.isEmpty ? String(localized: "Untitled") : entry.title), slide \(number(page))"))
            .accessibilityValue(isCurrent ? Text("Current section") : Text(verbatim: ""))
        } else {
            title
                .foregroundStyle(.secondary)
                .tag(entry.id)
                .id(entry.id)
                .selectionDisabled()
        }
    }
}
