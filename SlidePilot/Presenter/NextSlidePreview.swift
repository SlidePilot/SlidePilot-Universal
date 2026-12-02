import SlidePilotCore
import SlidePilotRendering
import SwiftUI

/// The slide after `currentPage`, or the end-of-deck page after the last slide (LAY-09).
struct NextSlidePreview: View {
    let cache: RenderCache
    let currentPage: Int
    var region: PageRegion = .full
    /// Links on the next slide work like on the current one, as in the old app (NAV-05).
    var pageLinkAction: ((Int) -> Void)?
    /// The next slide's drawing, read-only (DRAW-01).
    var drawings: DocumentDrawings?
    var numbers: SlideNumbers?

    var body: some View {
        let next = currentPage + 1
        if next < cache.info.pageCount {
            let surface = SlideSurface(cache: cache, page: next, region: region, role: .next, pageLinkAction: pageLinkAction, numbers: numbers)
            if let drawings {
                surface.drawingOverlay(drawings, page: next, region: region)
            } else {
                surface
            }
        } else {
            EndOfDeckView(aspectRatio: endPageSize)
        }
    }

    /// The old app sized the black page like the first page (`PDFPageView.displayBlank`).
    private var endPageSize: CGSize {
        guard let size = cache.info.pageSizes.first else { return CGSize(width: 4, height: 3) }
        return region.size(onPageOfSize: size)
    }
}

/// A black page with a short note, shown in place of the next slide after the last one.
///
/// Part of the slide surface: the old app showed a plain black page here. The note tells
/// it apart from a black slide in the deck (approved deviation, LAY-09).
struct EndOfDeckView: View {
    let aspectRatio: CGSize

    var body: some View {
        Color.black
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                Text("End of presentation")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.5)
                    .padding()
                    // The page is black in light and dark mode, so the text always uses the dark style.
                    .environment(\.colorScheme, .dark)
            }
            .slideOutline()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Next slide: end of presentation"))
    }
}
