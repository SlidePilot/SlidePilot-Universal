import SlidePilotCore
import SwiftUI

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
    /// The row's own width: without the sheet's Close button, which matters at large text sizes.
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
