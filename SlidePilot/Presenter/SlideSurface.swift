import OSLog
import SlidePilotCore
import SlidePilotRendering
import SwiftUI

nonisolated private let slideSurfaceLog = Logger(subsystem: "SlidePilot", category: "SlideSurface")

/// Shows one page region of the PDF as rendered by the `RenderCache`.
///
/// This is the slide surface, one of the few places where ADR 0010 allows custom drawing.
/// The view keeps the page's aspect ratio and asks the cache for an image at its own pixel
/// size; while a new page renders, the previous image stays visible to avoid flicker. A page
/// that cannot be rendered is shown blank.
struct SlideSurface: View {
    enum Role {
        case current
        case next
        /// The audience's slide on the presentation window or external display.
        case presentation
        /// The notes half of a split-notes page (NOTES-02).
        case notes
    }

    let cache: RenderCache
    let page: Int
    var region: PageRegion = .full
    var role: Role = .current
    /// Follows internal links (NAV-05); `nil` turns all links off, also URL links.
    var pageLinkAction: ((Int) -> Void)?
    /// Fades a new slide in over the previous one (LAY-07); only for the presentation.
    var crossfades = false
    /// The part of the slide that is shown, magnified (PRE-03).
    var zoom = SlideZoom()
    /// The slide numbers VoiceOver reads (NAV-10); `nil` counts pages.
    var numbers: SlideNumbers?
    /// Drawn read-only over the shown slide image, keyed like it, so a drawing changes and
    /// fades with its slide (DRAW-01, LAY-07). Only the presentation passes it; other
    /// surfaces use `drawingOverlay`.
    var drawings: Drawings?

    /// The drawing the presentation shows over its slide.
    enum Drawings {
        /// The document's drawings, including the stroke in progress (DRAW-01).
        case live(DocumentDrawings)
        /// The drawing of a frozen slide, as it was when the freeze began (CUR-05).
        case frozen(PageDrawing)
    }

    @Environment(\.displayScale) private var displayScale
    @Environment(\.openURL) private var openURL
    @State private var slide: RenderedSlide?
    @State private var box: PixelSize?
    /// Tells the cache how large the slide is shown here, so it renders slides large enough for
    /// every surface (PRE-01).
    @State private var registration = SurfaceRegistration()
    @State private var pageLinks: PageLinks?
    @State private var pageMovies: PageMovies?
    @Environment(LinkedFiles.self) private var linkedFiles: LinkedFiles?
    /// Whether the last render failed and the page is shown blank, still with its drawing.
    @State private var isBlank = false
    /// Counts crossfaded slide changes, so the new slide is a new view on top of the old one.
    @State private var generation = 0
    /// The cache the shown image came from; a reloaded PDF fades in too (LAY-07).
    @State private var slideCache: ObjectIdentifier?
    /// The visible part of the zoomed slide, rendered sharply; lies over the enlarged slide.
    @State private var sharpPart: SharpPart?
    /// The zoom of the shown image, which stays while the next slide is still loading.
    @State private var shownZoom = SlideZoom()

    private struct LinkRequest: Equatable {
        let cache: ObjectIdentifier
        let page: Int
    }

    /// The links of one page of one cache, so a page change never shows stale links.
    private struct PageLinks {
        let cache: ObjectIdentifier
        let page: Int
        let links: [SlideLink]
    }

    /// The videos of one page of one cache (NAV-07).
    private struct PageMovies {
        let cache: ObjectIdentifier
        let page: Int
        let movies: [SlideMovie]
    }

    private struct Request: Equatable {
        /// A reloaded PDF comes with a new cache (DOC-08); the old image stays until the
        /// new one is rendered.
        let cache: ObjectIdentifier
        let page: Int
        let region: PageRegion
        let box: PixelSize?
    }

    /// Asks for a sharp image of what is visible. Without zoom only the slide matters.
    private struct SharpRequest: Equatable {
        let slide: Request
        let zoom: SlideZoom
    }

    /// A part with the cache it came from: another PDF may have the same page and region.
    struct SharpPart {
        let cache: ObjectIdentifier
        let part: RenderedSlidePart
    }

    private var request: Request {
        Request(cache: ObjectIdentifier(cache), page: page, region: region, box: box)
    }

    var body: some View {
        let scale = displayScale
        // A blank page until the first render arrives: PDF pages are drawn on white paper.
        Color.white
            .aspectRatio(regionSize, contentMode: .fit)
            .overlay {
                ZStack {
                    if let slide {
                        ZoomedSlideImage(
                            slide: slide,
                            sharpPart: sharpPart?.cache == slideCache ? sharpPart?.part : nil,
                            scale: scale,
                            zoom: imageZoom
                        )
                            .id(generation)
                            .zIndex(Double(generation))
                            .transition(SlideFadeTransition())
                    }
                }
            }
            .overlay {
                SlideLinkLayer(links: links, region: region, zoom: zoom, follow: follow)
            }
            .onGeometryChange(for: PixelSize.self) { proxy in
                PixelSize(
                    width: Int((proxy.size.width * scale).rounded(.up)),
                    height: Int((proxy.size.height * scale).rounded(.up))
                )
            } action: { newBox in
                box = newBox
            }
            .task(id: request) {
                await load()
            }
            .onDisappear { registration.withdraw() }
            .task(id: SharpRequest(slide: request, zoom: zoom)) {
                await loadSharpPart()
            }
            .onChange(of: showsCurrentSlide ? zoom : nil) { _, zoom in
                if let zoom { shownZoom = zoom }
            }
            .task(id: LinkRequest(cache: ObjectIdentifier(cache), page: page)) {
                await loadLinks()
            }
            .task(id: LinkRequest(cache: ObjectIdentifier(cache), page: page)) {
                await loadMovies()
            }
            // The presentation shows the slide on black without a frame.
            .slideOutline(role != .presentation)
            .accessibilityElement(children: .ignore)
            // The slide itself: the enlarged image reaches beyond it (PRE-03).
            .contentShape(.accessibility, .rect)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(zoom.isZoomed ? Text("Zoom \(zoom.percentText)") : Text(verbatim: ""))
            .accessibilityAddTraits(.isImage)
            .accessibilityActions {
                ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                    Button { follow(link) } label: { link.accessibilityActionName }
                }
            }
            // After the slide's own accessibility element, so VoiceOver reaches the players.
            .overlay {
                SlideMovieLayer(
                    movies: shownMovies?.movies ?? [],
                    region: region,
                    zoom: zoom,
                    page: shownMovies?.page ?? page,
                    isPresenter: role == .current
                )
            }
            // Above the videos, like `drawingOverlay` on the presenter. The drawing of the
            // page the image shows, not of the current page, with the image's generation:
            // it changes and fades with its slide (DRAW-01, LAY-07).
            .overlay {
                ZStack {
                    if slide != nil || isBlank, let drawings {
                        let page = slide?.pageIndex ?? page
                        let section = (slide?.region ?? region).drawingSection
                        Group {
                            switch drawings {
                            case .live(let drawings):
                                ReadOnlyDrawingLayer(drawings: drawings, page: page, section: section, zoom: imageZoom)
                            case .frozen(let drawing):
                                DrawingCanvas(drawing: drawing, section: section, zoom: imageZoom)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                            .id(generation)
                            // Strokes are transparent around them, so the old drawing has
                            // to fade out while the new one fades in.
                            .transition(.opacity)
                    }
                }
            }
    }

    /// The zoom of the shown image: the previous slide keeps its own until the new one is there.
    private var imageZoom: SlideZoom {
        showsCurrentSlide || slide == nil ? zoom : shownZoom
    }

    /// The links of the shown page and region, empty while links are off.
    private var links: [SlideLink] {
        guard pageLinkAction != nil, let pageLinks,
              pageLinks.cache == ObjectIdentifier(cache), pageLinks.page == page
        else { return [] }
        return pageLinks.links.filter { $0.unitRect(in: region) != nil }
    }

    /// The videos to show and the page they belong to. The next-slide preview shows only
    /// the PDF's poster. Right after a change to the neighbouring page the previous page's
    /// videos stay until the new page's are read, so a video that plays on across overlay
    /// build steps keeps its player view and never flashes the poster (#140).
    private var shownMovies: PageMovies? {
        guard role != .next, role != .notes, let pageMovies,
              pageMovies.cache == ObjectIdentifier(cache), abs(pageMovies.page - page) <= 1
        else { return nil }
        return pageMovies
    }

    private func follow(_ link: SlideLink) {
        switch link.target {
        case .page(let index): pageLinkAction?(index)
        case .url(let url): openURL(url)
        case .file(let reference): linkedFiles?.open(reference)
        }
    }

    private func loadMovies() async {
        guard role != .next, role != .notes, linkedFiles != nil else { return }
        let movies = await cache.movies(page: page)
        guard !Task.isCancelled else { return }
        pageMovies = PageMovies(cache: ObjectIdentifier(cache), page: page, movies: movies)
    }

    private func loadLinks() async {
        guard pageLinkAction != nil else { return }
        let links = await cache.links(page: page)
        guard !Task.isCancelled else { return }
        pageLinks = PageLinks(cache: ObjectIdentifier(cache), page: page, links: links)
    }

    private var regionSize: CGSize {
        let pageSize = cache.info.pageSizes.indices.contains(page) ? cache.info.pageSizes[page] : .zero
        let size = region.size(onPageOfSize: pageSize)
        return size.width > 0 && size.height > 0 ? size : CGSize(width: 4, height: 3)
    }

    private var accessibilityLabel: Text {
        let counter = SlideCounter(page: page, pageCount: cache.info.pageCount, numbers: numbers)
        let number = counter.number
        let count = counter.count
        let label = switch role {
        case .current: Text("Current slide, \(number) of \(count)")
        case .next: Text("Next slide, \(number) of \(count)")
        case .presentation: Text("Presentation, slide \(number) of \(count)")
        case .notes: Text("Notes slide, \(number) of \(count)")
        }
        guard let step = counter.step else { return label }
        return Text("\(label), step \(step.index) of \(step.count)", comment: "VoiceOver: a slide and which of its build steps is shown, e.g. “Current slide, 2 of 10, step 1 of 3”.")
    }

    /// Whether the surface shows the slide the presenter is on, whose neighbors the cache
    /// pre-renders. A frozen audience screen keeps an older one (CUR-05); it only stays
    /// registered with its size, so the current slide is ready for it when the freeze ends.
    private var showsPresentersSlide: Bool {
        switch role {
        case .current: return true
        case .presentation:
            if case .frozen = drawings { return false }
            return true
        case .next, .notes: return false
        }
    }

    private func load() async {
        // A task cancelled before it started belongs to a surface that is gone or changed.
        guard !Task.isCancelled else { return }
        guard let box, box.width > 0, box.height > 0 else {
            registration.withdraw()
            return
        }
        registration.update(in: cache.surfaceSizes, region: region, box: box)
        // Live window resizing changes the size many times a second; wait until it settles
        // before rendering the same page again at a new size.
        if slide?.pageIndex == page, slide?.region == region {
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { return }
        }
        if showsPresentersSlide {
            await cache.focus(on: page, region: region)
        }
        let rendered: RenderedSlide
        do {
            rendered = try await cache.image(page: page, region: region, fitting: box)
        } catch {
            guard !Task.isCancelled else { return }
            slideSurfaceLog.error("Rendering page \(page + 1) failed: \(String(describing: error), privacy: .public)")
            // A blank page instead of another slide under this number. The right slide stays,
            // also when only a new size of it failed.
            if !showsCurrentSlide {
                slide = nil
                sharpPart = nil
                isBlank = true
            }
            return
        }
        guard !Task.isCancelled else { return }
        isBlank = false
        let renderedCache = ObjectIdentifier(cache)
        let isNewSlide = slide.map {
            $0.pageIndex != rendered.pageIndex || $0.region != rendered.region || slideCache != renderedCache
        } ?? false
        // Keeps a part that was rendered before the slide itself.
        let isPartOutdated = sharpPart?.cache != renderedCache
            || sharpPart?.part.pageIndex != rendered.pageIndex || sharpPart?.part.region != rendered.region
        slideCache = renderedCache
        guard crossfades, isNewSlide else {
            // The same view shows the new image at once: no transition runs.
            slide = rendered
            if isPartOutdated { sharpPart = nil }
            return
        }
        withAnimation(.easeInOut(duration: SlideCrossfade.duration)) {
            generation += 1
            slide = rendered
            if isPartOutdated { sharpPart = nil }
        }
    }

    /// Whether the shown image is the slide that should be shown, not the previous one.
    private var showsCurrentSlide: Bool {
        slide?.pageIndex == page && slide?.region == region && slideCache == ObjectIdentifier(cache)
    }

    private func loadSharpPart() async {
        guard let box, box.width > 0, box.height > 0 else { return }
        guard zoom.isZoomed else {
            // The previous slide keeps its part until the new one replaces it (`load()`).
            if showsCurrentSlide { sharpPart = nil }
            return
        }
        let cache = cache
        // A pinch or pan changes the zoom many times a second; render once it pauses. Until
        // then the enlarged slide and the last part move along.
        try? await Task.sleep(for: .milliseconds(120))
        if Task.isCancelled { return }
        guard let part = try? await cache.part(zoom.visibleRect, page: page, region: region, fitting: box),
              !Task.isCancelled
        else { return }
        sharpPart = SharpPart(cache: ObjectIdentifier(cache), part: part)
    }
}

/// The crossfade of LAY-07: the new slide fades in; the old one stays below it until the fade
/// ends. A removal transition keeps a view only while it animates something, so the old
/// slide goes to an opacity that cannot be seen to differ from 1 (an empty or zero-length
/// removal animation drops it at once and the page base shows through).
private struct SlideFadeTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.opacity(opacity(in: phase))
    }

    private func opacity(in phase: TransitionPhase) -> Double {
        switch phase {
        case .willAppear: 0
        case .identity: 1
        case .didDisappear: 0.999
        }
    }
}

/// The image of a slide, enlarged and moved to the visible part while zoomed (PRE-03).
private struct ZoomedSlideImage: View {
    let slide: RenderedSlide
    let sharpPart: RenderedSlidePart?
    let scale: CGFloat
    let zoom: SlideZoom

    var body: some View {
        if zoom.isZoomed {
            GeometryReader { proxy in
                let size = proxy.size
                placed(Image(decorative: slide.image, scale: scale), at: PageRegion.full.unitRect, in: size)
                if let sharpPart, sharpPart.pageIndex == slide.pageIndex, sharpPart.region == slide.region {
                    placed(Image(decorative: sharpPart.image, scale: scale), at: sharpPart.part, in: size)
                }
            }
            .clipped()
            // Clipping does not limit touches or the VoiceOver frame.
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else {
            Image(decorative: slide.image, scale: scale)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
        }
    }

    private func placed(_ image: Image, at slideRect: CGRect, in size: CGSize) -> some View {
        let rect = zoom.viewRect(of: slideRect)
        return image
            .resizable()
            .interpolation(.high)
            .frame(width: rect.width * size.width, height: rect.height * size.height)
            .offset(x: rect.minX * size.width, y: rect.minY * size.height)
    }
}

extension View {
    /// A hairline around a slide, so white pages stand out from a light window background
    /// and black pages from a dark one.
    func slideOutline(_ isShown: Bool = true) -> some View {
        overlay {
            if isShown {
                Rectangle().strokeBorder(.separator, lineWidth: 1)
            }
        }
    }
}
