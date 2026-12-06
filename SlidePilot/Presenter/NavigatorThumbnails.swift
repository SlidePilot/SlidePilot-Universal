import SlidePilotCore
import SwiftUI

/// The navigator's thumbnails in the chosen style: one per row, or a grid with as many
/// columns as fit.
struct NavigatorThumbnails<Thumbnail: View>: View {
    let style: NavigatorStyle
    /// All pages, or the matches of a search (#169).
    let pages: [Int]
    /// The grid's columns, as many as fit (`NavigatorGrid`).
    let columns: Int
    @ViewBuilder let thumbnail: (Int) -> Thumbnail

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
                        repeating: GridItem(.flexible(), spacing: SlideNavigator.gridSpacing, alignment: .top),
                        count: columns
                    ),
                    spacing: SlideNavigator.gridSpacing
                ) {
                    ForEach(pages, id: \.self, content: thumbnail)
                }
                .padding(.horizontal, SlideNavigator.margin)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
