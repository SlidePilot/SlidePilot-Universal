import SlidePilotCore
import SlidePilotRendering
import SwiftUI

/// The registry of open documents, shared by all scenes (DOC-04).
typealias SessionRegistry = PresentationRegistry<PresentationSession>

/// What the audience sees: the current slide on black (DOC-04). Shown by the Mac
/// presentation window and the iPad external display. The drawing lies below the curtain;
/// the pointer stays above it, like in the old app (PTR-01).
struct PresentationView: View {
    let session: PresentationSession
    /// Where the slide is, for the pointer above the curtain.
    @State private var slideFrame = CGRect.zero
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let frozen = session.frozenSlide
        ZStack {
            Color.black
            slide(frozen)
            // Opaque, so it also hides the drawing (DRAW-09) and blocks clicks on the
            // slide's links while shown.
            CurtainCover(curtain: session.curtain)
            BreakCover(countdown: session.breakCountdown)
            // The pointer points at the presenter's slide, not the frozen one (CUR-05).
            if frozen == nil {
                PresentationPointerLayer(session: session, slideFrame: slideFrame)
            }
        }
        .coordinateSpace(.named(Self.space))
        .ignoresSafeArea()
        .presentationPointerStyle(session)
        // The same players as the presenter, so the videos play mirrored (NAV-07).
        .environment(session.linkedFiles)
        #if os(macOS)
        // A click makes the presentation window key; the keys keep working there (NAV-01).
        .slideNavigationKeys(session)
        .blackCurtainKey(session)
        .freezeKey(session)
        .breakEndKeys(session)
        #endif
    }

    /// The slide the audience sees: the presenter's, or the frozen one (CUR-05). The same
    /// surface while frozen, so ending the freeze crossfades like a slide change.
    private func slide(_ frozen: FrozenSlide?) -> some View {
        // A reload may have made the deck shorter (DOC-08).
        let page = frozen.map { min($0.page, max(session.position.pageCount - 1, 0)) } ?? session.currentPage
        // A click on a link of the frozen slide would change the presenter's slide unseen.
        var linkAction: ((Int) -> Void)?
        if frozen == nil { linkAction = session.showPage }
        // The frozen slide's videos show the PDF's still image: the presenter may play them
        // without the audience seeing it.
        let linkedFiles: LinkedFiles? = frozen == nil ? session.linkedFiles : nil
        // Over a frozen slide only its own drawing, as it was when the freeze began.
        let liveDrawings = frozen == nil ? session.drawing.drawings : Self.noDrawings
        return SlideSurface(
            cache: session.cache,
            page: page,
            region: frozen?.region ?? session.audienceRegion,
            role: .presentation,
            pageLinkAction: linkAction,
            crossfades: SlideCrossfade.isActive(setting: settings.crossfadesSlides, reduceMotion: reduceMotion),
            zoom: frozen?.zoom ?? session.zoom.current,
            numbers: session.slideNumbers
        )
        .overlay {
            if let frozen {
                DrawingCanvas(drawing: frozen.drawing, section: frozen.region.drawingSection, zoom: frozen.zoom)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        // Read-only and live while it is drawn (DRAW-01).
        .drawingOverlay(liveDrawings, page: session.currentPage, region: session.audienceRegion, zoom: session.zoom.current, isOutlined: false)
        .audienceZoomInput(session, in: .presentation)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { slideFrame = $0 }
        .environment(linkedFiles)
    }

    private nonisolated static let space = "presentation"
    /// Nothing to draw over a frozen slide but its own drawing.
    private static let noDrawings = DocumentDrawings()
}
