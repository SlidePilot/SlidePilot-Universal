import SlidePilotCore
import SwiftUI

/// How the slide navigator arranges the thumbnails (LAY-11). One choice for the whole app.
enum NavigatorStyle: String, CaseIterable {
    case list, grid

    static let storageKey = "navigatorStyle"
}

/// Switches the navigator between the list and the grid (LAY-11).
struct NavigatorStylePicker: View {
    @AppStorage(NavigatorStyle.storageKey) private var style = NavigatorStyle.list

    var body: some View {
        Picker("Slide Arrangement", selection: $style) {
            Label("List", systemImage: "list.bullet").tag(NavigatorStyle.list)
            Label("Grid", systemImage: "square.grid.2x2").tag(NavigatorStyle.grid)
        }
        .pickerStyle(.segmented)
        .labelStyle(.iconOnly)
        .labelsHidden()
        .fixedSize()
        .help(Text("Show the slides as a list or a grid (G)"))
    }
}

/// Adds the list and grid switch to the page field: next to it, or below it in a narrow
/// navigator.
struct NavigatorStyleSwitch: ViewModifier {
    @State private var width = 0.0
    @ScaledMetric(relativeTo: .body) private var minimumRowWidth = 210.0

    func body(content: Content) -> some View {
        // One layout that changes, so the page field keeps its focus and text.
        let layout = width < minimumRowWidth
            ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            content
            NavigatorStylePicker()
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }
}

/// The navigator's thumbnails in the chosen style: one per row, or a grid with as many
/// columns as fit.
struct NavigatorThumbnails<Thumbnail: View>: View {
    let style: NavigatorStyle
    let pageCount: Int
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
            case .list:
                LazyVStack(spacing: 0) {
                    ForEach(0..<pageCount, id: \.self, content: thumbnail)
                }
            case .grid:
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: Self.spacing, alignment: .top),
                        count: fittingColumns
                    ),
                    spacing: Self.spacing
                ) {
                    ForEach(0..<pageCount, id: \.self, content: thumbnail)
                }
                .padding(.horizontal, Self.inset)
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 - 2 * Self.inset }
        .onChange(of: fittingColumns, initial: true) { columns = $1 }
    }
}

extension View {
    /// The plain **G** (LAY-11): opens the navigator in the grid, or switches between list and
    /// grid while it is open. Not in the menu bar (product-owner decision 2026-12-01), so a
    /// hidden button carries the shortcut. Like **O**, it is off while text is edited and in
    /// draw mode (DRAW-05).
    func navigatorGridKey(_ session: PresentationSession) -> some View {
        background { NavigatorGridKey(session: session) }
    }
}

private struct NavigatorGridKey: View {
    let session: PresentationSession
    @AppStorage(NavigatorStyle.storageKey) private var style = NavigatorStyle.list

    var body: some View {
        Button("Slide Arrangement") {
            if session.isNavigatorDisplayed {
                style = style == .list ? .grid : .list
            } else {
                style = .grid
                session.isNavigatorDisplayed = true
            }
        }
        .plainKeyShortcut("g")
        .disabled(session.drawing.isActive)
        .hidden()
        .accessibilityHidden(true)
    }
}
