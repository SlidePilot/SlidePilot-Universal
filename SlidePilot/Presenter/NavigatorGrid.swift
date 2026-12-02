import SlidePilotCore
import SwiftUI

/// How the slide navigator arranges the thumbnails (LAY-11), or the PDF's outline instead
/// (LAY-12). One choice for the whole app.
enum NavigatorStyle: String, CaseIterable {
    case list, grid, contents

    static let storageKey = "navigatorStyle"

    /// The style the navigator shows: a PDF without an outline shows the list instead of the
    /// contents, and the stored choice stays for the next PDF.
    func shown(hasOutline: Bool) -> NavigatorStyle {
        self == .contents && !hasOutline ? .list : self
    }
}

/// Switches the navigator between the list, the grid (LAY-11) and, if the PDF has an
/// outline, the contents (LAY-12).
struct NavigatorStylePicker: View {
    let hasOutline: Bool
    @AppStorage(NavigatorStyle.storageKey) private var style = NavigatorStyle.list

    var body: some View {
        Picker("Slide Arrangement", selection: shownStyle) {
            Label("List", systemImage: "list.bullet").tag(NavigatorStyle.list)
            Label("Grid", systemImage: "square.grid.2x2").tag(NavigatorStyle.grid)
            if hasOutline {
                Label("Contents", systemImage: "list.bullet.indent").tag(NavigatorStyle.contents)
            }
        }
        .pickerStyle(.segmented)
        .labelStyle(.iconOnly)
        .labelsHidden()
        .fixedSize()
        .help(hasOutline
            ? Text("Show the slides as a list or a grid, or the table of contents")
            : Text("Show the slides as a list or a grid"))
    }

    private var shownStyle: Binding<NavigatorStyle> {
        Binding {
            style.shown(hasOutline: hasOutline)
        } set: {
            style = $0
        }
    }
}

/// Adds the style switch to the page field: next to it, or below it in a narrow navigator.
struct NavigatorStyleSwitch: ViewModifier {
    let hasOutline: Bool
    @State private var width = 0.0
    @ScaledMetric(relativeTo: .body) private var minimumRowWidth = 210.0
    /// The contents segment needs room as well.
    @ScaledMetric(relativeTo: .body) private var contentsSegmentWidth = 40.0

    func body(content: Content) -> some View {
        // One layout that changes, so the page field keeps its focus and text.
        let minimum = minimumRowWidth + (hasOutline ? contentsSegmentWidth : 0)
        let layout = width < minimum
            ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            content
            NavigatorStylePicker(hasOutline: hasOutline)
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }
}

/// The navigator's thumbnails in the chosen style: one per row, or a grid with as many
/// columns as fit.
struct NavigatorThumbnails<Thumbnail: View>: View {
    let style: NavigatorStyle
    /// All pages, or the matches of a search (#169).
    let pages: [Int]
    /// The grid's columns, for the scroll position after a change.
    @Binding var columns: Int
    @ViewBuilder let thumbnail: (Int) -> Thumbnail

    @ScaledMetric(relativeTo: .caption) private var minimumItemWidth = 140.0
    @State private var width = 0.0

    private static var spacing: CGFloat { 12 }
    private static var inset: CGFloat { 16 }

    private var fittingColumns: Int {
        NavigatorGrid.columns(width: width, minimumItemWidth: minimumItemWidth, spacing: Self.spacing)
    }

    var body: some View {
        Group {
            switch style {
            // The contents are no thumbnails; `SlideNavigator` shows `NavigatorOutline` instead.
            case .list, .contents:
                LazyVStack(spacing: 0) {
                    ForEach(pages, id: \.self, content: thumbnail)
                }
            case .grid:
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: Self.spacing, alignment: .top),
                        count: fittingColumns
                    ),
                    spacing: Self.spacing
                ) {
                    ForEach(pages, id: \.self, content: thumbnail)
                }
                .padding(.horizontal, Self.inset)
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 - 2 * Self.inset }
        .onChange(of: fittingColumns, initial: true) { columns = $1 }
    }
}
