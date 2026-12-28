import CoreGraphics
import Foundation
import Testing
@testable import SlidePilotRendering

/// A slide surface as the app uses the cache: it registers its size, moves the neighborhood to
/// its slide and asks for the image.
@MainActor
final class TestSurface {
    let cache: RenderCache
    let region: PageRegion
    private(set) var box: PixelSize
    private let registration = SurfaceRegistration()

    init(_ cache: RenderCache, _ box: PixelSize, region: PageRegion = .full) {
        self.cache = cache
        self.box = box
        self.region = region
        registration.update(in: cache.surfaceSizes, region: region, box: box)
    }

    func resize(to box: PixelSize) {
        self.box = box
        registration.update(in: cache.surfaceSizes, region: region, box: box)
    }

    func disappear() {
        registration.withdraw()
    }

    func focus(on page: Int) async {
        await cache.focus(on: page, region: region)
    }

    /// The image of a surface that does not show the presenter's slide.
    func image(_ page: Int) async throws -> RenderedSlide {
        try await cache.image(page: page, region: region, fitting: box)
    }

    @discardableResult
    func show(_ page: Int) async throws -> RenderedSlide {
        await focus(on: page)
        return try await image(page)
    }
}

/// PRE-01: one size rule for all surfaces. A slide is rendered at the largest size at which its
/// region is shown now, so no surface renders it again.
@Suite(.timeLimit(.minutes(1))) @MainActor final class SurfaceSizesTests {
    private static let presenterBox = PixelSize(width: 1000, height: 750)
    /// 4K; the 4:3 slide needs 2880×2160.
    private static let audienceBox = PixelSize(width: 3840, height: 2160)
    private static let presenterSize = presenterBox.aspectFit(TestPDF.pageSize)
    private static let audienceSize = audienceBox.aspectFit(TestPDF.pageSize)

    private func makeCache(
        pages: Int = 12, budget: Int = 512 << 20, surfaceSizes: SurfaceSizes = SurfaceSizes()
    ) throws -> RenderCache {
        let data = TestPDF.make(pages: pages)
        return RenderCache(
            data: data, info: try PDFInspector.inspect(data),
            configuration: .init(budgetBytes: budget, thumbnailBudgetBytes: 1 << 20, backgroundWorkers: 2),
            surfaceSizes: surfaceSizes
        )
    }

    /// Keeps the surfaces for the whole test: a released one no longer counts.
    private var surfaces: [TestSurface] = []

    private func makeSurface(_ cache: RenderCache, _ box: PixelSize, region: PageRegion = .full) -> TestSurface {
        let surface = TestSurface(cache, box, region: region)
        surfaces.append(surface)
        return surface
    }

    /// Waits until the neighborhood is rendered.
    private func finishJobs(of cache: RenderCache) async throws {
        while await cache.runningJobs > 0 { try await Task.sleep(for: .milliseconds(1)) }
    }

    private func sizes(of pages: ClosedRange<Int>, in cache: RenderCache) async -> [PixelSize?] {
        var sizes: [PixelSize?] = []
        for page in pages { sizes.append(await cache.cachedSize(page: page, region: .full)) }
        return sizes
    }

    @Test func neighborsAreReadyAtAudienceSize() async throws {
        let cache = try makeCache(pages: 6)
        let presenter = makeSurface(cache, Self.presenterBox)
        try await presenter.show(0)
        let audience = makeSurface(cache, Self.audienceBox)
        try await audience.show(0)
        try await finishJobs(of: cache)

        #expect(await sizes(of: 0...3, in: cache) == Array(repeating: Self.audienceSize, count: 4))
        let next = try await cache.image(page: 1, region: .full, fitting: PixelSize(width: 1, height: 1))
        #expect(next.pixelSize.covers(Self.audienceSize))
    }

    /// Whichever surface comes first, the slides that come near are rendered once.
    @Test(arguments: [true, false])
    func slideChangeRendersOnlyTheNewNeighborOnce(audienceFirst: Bool) async throws {
        let cache = try makeCache()
        let presenter = makeSurface(cache, Self.presenterBox)
        let audience = makeSurface(cache, Self.audienceBox)
        let preview = makeSurface(cache, PixelSize(width: 400, height: 300))
        try await presenter.show(2)
        try await finishJobs(of: cache)
        let before = await cache.startedJobs

        for surface in audienceFirst ? [audience, presenter] : [presenter, audience] {
            try await surface.show(3)
        }
        _ = try await preview.image(4)
        try await finishJobs(of: cache)

        #expect(await cache.startedJobs == before + 1)
        #expect(await cache.cachedSize(page: 6, region: .full) == Self.audienceSize)
    }

    /// After a jump nothing is cached. The preview may ask before the neighborhood has moved.
    @Test func jumpRendersEverySlideOnce() async throws {
        let cache = try makeCache()
        let presenter = makeSurface(cache, Self.presenterBox)
        let audience = makeSurface(cache, Self.audienceBox)
        let preview = makeSurface(cache, PixelSize(width: 400, height: 300))
        try await presenter.show(0)
        try await finishJobs(of: cache)
        let before = await cache.startedJobs

        _ = try await preview.image(8)
        try await presenter.show(7)
        try await audience.show(7)
        try await finishJobs(of: cache)

        #expect(await cache.startedJobs == before + 5)
        #expect(await sizes(of: 6...10, in: cache) == Array(repeating: Self.audienceSize, count: 5))
    }

    @Test func sizeGoesBackWhenTheAudienceSurfaceDisappears() async throws {
        let cache = try makeCache()
        let presenter = makeSurface(cache, Self.presenterBox)
        let audience = makeSurface(cache, Self.audienceBox)
        try await presenter.show(1)
        try await finishJobs(of: cache)
        let before = await cache.startedJobs

        audience.disappear()
        // The larger images still serve the presenter.
        try await presenter.show(1)
        try await finishJobs(of: cache)
        #expect(await cache.startedJobs == before)

        try await presenter.show(8)
        try await finishJobs(of: cache)
        #expect(await sizes(of: 7...11, in: cache) == Array(repeating: Self.presenterSize, count: 5))
    }

    @Test func releasedRegistrationIsWithdrawn() async throws {
        let sizes = SurfaceSizes()
        var registration: SurfaceRegistration? = SurfaceRegistration()
        registration?.update(in: sizes, region: .full, box: Self.audienceBox)
        #expect(sizes.boxes(showing: .full) == [Self.audienceBox])
        registration = nil
        #expect(sizes.boxes(showing: .full).isEmpty)
    }

    /// The external display follows the active window, also to another document.
    @Test func surfaceLeavesTheDocumentItNoLongerShows() {
        let first = SurfaceSizes()
        let second = SurfaceSizes()
        let registration = SurfaceRegistration()
        registration.update(in: first, region: .full, box: Self.audienceBox)
        registration.update(in: second, region: .full, box: Self.audienceBox)
        #expect(first.boxes(showing: .full).isEmpty)
        #expect(second.boxes(showing: .full) == [Self.audienceBox])
    }

    @Test func resizedSurfaceCountsWithItsNewSizeOnly() async throws {
        let cache = try makeCache()
        let presenter = makeSurface(cache, Self.presenterBox)
        let audience = makeSurface(cache, Self.audienceBox)
        audience.resize(to: PixelSize(width: 1600, height: 1200))
        try await presenter.show(1)
        try await finishJobs(of: cache)
        let size = PixelSize(width: 1600, height: 1200).aspectFit(TestPDF.pageSize)
        #expect(await sizes(of: 0...4, in: cache) == Array(repeating: size, count: 5))
    }

    /// DOC-08: the presenter may ask the new cache first; it still renders for the audience.
    @Test func reloadedDocumentRendersAtAudienceSizeAtOnce() async throws {
        let first = try makeCache()
        let presenter = makeSurface(first, Self.presenterBox)
        let audience = makeSurface(first, Self.audienceBox)
        try await presenter.show(1)

        let reloaded = try makeCache(surfaceSizes: first.surfaceSizes)
        await reloaded.focus(on: 1, region: .full)
        _ = try await reloaded.image(page: 1, region: .full, fitting: presenter.box)
        _ = try await reloaded.image(page: 1, region: .full, fitting: audience.box)
        try await finishJobs(of: reloaded)
        #expect(await reloaded.startedJobs == 5)
    }

    /// CUR-05: the frozen screen keeps its slide, and the presenter's is ready when it ends.
    @Test func frozenAudienceScreenKeepsTheSize() async throws {
        let cache = try makeCache()
        let presenter = makeSurface(cache, Self.presenterBox)
        let audience = makeSurface(cache, Self.audienceBox)
        try await audience.show(0)
        for page in 1...5 { try await presenter.show(page) }
        try await finishJobs(of: cache)
        let before = await cache.startedJobs
        try await audience.show(5)
        #expect(await cache.startedJobs == before)
    }

    /// The notes half, or a frozen screen from before the split position changed.
    @Test func surfacesOfAnotherRegionDoNotCount() async throws {
        let cache = try makeCache()
        let presenter = makeSurface(cache, Self.presenterBox, region: .leftHalf)
        let notes = makeSurface(cache, Self.audienceBox, region: .rightHalf)
        try await presenter.show(1)
        try await finishJobs(of: cache)
        let size = Self.presenterBox.aspectFit(PageRegion.leftHalf.size(onPageOfSize: TestPDF.pageSize))
        #expect(await cache.cachedSize(page: 2, region: .leftHalf) == size)
        #expect(await cache.cachedSize(page: 2, region: .rightHalf) == nil)
        #expect(try await notes.image(1).pixelSize.covers(size))
    }

    /// Five slides at audience size do not fit: the farthest ones are left out instead of
    /// being rendered and pushing out nearer ones on every slide change.
    @Test func neighborhoodEndsWhereTheBudgetEnds() async throws {
        let budget = Self.audienceSize.imageBytes * 7 / 2
        let cache = try makeCache(budget: budget)
        let presenter = makeSurface(cache, Self.presenterBox)
        let audience = makeSurface(cache, Self.audienceBox)
        try await presenter.show(1)
        try await finishJobs(of: cache)
        #expect(Set(await cache.cachedKeys.map(\.page)) == [0, 1, 2])
        #expect(await cache.usedBytes <= budget)

        for page in 2...6 {
            let before = await cache.startedJobs
            try await presenter.show(page)
            try await audience.show(page)
            try await finishJobs(of: cache)
            #expect(await cache.startedJobs == before + 1)
            #expect(Set(await cache.cachedKeys.map(\.page)) == [page - 1, page, page + 1])
            #expect(await cache.usedBytes <= budget)
        }
    }

    @Test func currentAndNextAreRenderedWhateverTheBudget() async throws {
        let cache = try makeCache(budget: 1)
        let audience = makeSurface(cache, Self.audienceBox)
        try await audience.show(3)
        try await finishJobs(of: cache)
        #expect(Set(await cache.cachedKeys.map(\.page)) == [3, 4])
        await cache.shrinkToNeighborhood()
        #expect(await sizes(of: 3...4, in: cache) == [Self.audienceSize, Self.audienceSize])
    }
}
