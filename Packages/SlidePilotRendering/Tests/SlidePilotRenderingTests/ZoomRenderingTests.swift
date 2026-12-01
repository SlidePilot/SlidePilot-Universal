import CoreGraphics
import Foundation
import Testing
@testable import SlidePilotCore
@testable import SlidePilotRendering

@Suite struct ZoomRenderingTests {
    private static let box = PixelSize(width: 400, height: 300)

    private func makeCache(_ data: Data = TestPDF.make(pages: 1)) throws -> RenderCache {
        RenderCache(data: data, info: try PDFInspector.inspect(data))
    }

    @Test func partsUseTheTopLeftOrigin() {
        let rect = CGRect(x: 100, y: 50, width: 200, height: 100)
        #expect(PageGeometry.rect(of: CGRect(x: 0, y: 0, width: 1, height: 1), in: rect) == rect)
        #expect(PageGeometry.rect(of: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.25), in: rect)
            == CGRect(x: 200, y: 125, width: 100, height: 25))
    }

    /// The part fills the whole box: it is rendered at the zoomed size, not scaled up.
    @Test func rendersThePartAtFullSize() async throws {
        let cache = try makeCache()
        let part = CGRect(x: 0.4, y: 0.25, width: 0.2, height: 0.2)
        let rendered = try await cache.part(part, page: 0, region: .full, fitting: PixelSize(width: 1440, height: 1080))
        #expect(PixelSize(width: rendered.image.width, height: rendered.image.height) == PixelSize(width: 1440, height: 1080))
        #expect(rendered.part == part)
        // The page is red on the left and blue on the right; the edge is in the middle of the
        // part, and sharp within a fraction of a percent.
        #expect(PixelProbe.color(of: rendered.image, atUnit: CGPoint(x: 0.497, y: 0.5)) == .red)
        #expect(PixelProbe.color(of: rendered.image, atUnit: CGPoint(x: 0.503, y: 0.5)) == .blue)
    }

    @Test func partsOfAHalfAreRelativeToTheHalf() async throws {
        let cache = try makeCache()
        // The right end of the left half is still red.
        let right = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        let left = try await cache.part(right, page: 0, region: .leftHalf, fitting: Self.box)
        #expect(PixelProbe.color(of: left.image, atUnit: CGPoint(x: 0.95, y: 0.5)) == .red)
        let other = try await cache.part(right, page: 0, region: .rightHalf, fitting: Self.box)
        #expect(PixelProbe.color(of: other.image, atUnit: CGPoint(x: 0.05, y: 0.5)) == .blue)
    }

    /// Turned 90° clockwise, the red half is on top.
    @Test func partsFollowThePageRotation() async throws {
        let cache = try makeCache(TestPDF.rotating(TestPDF.make(pages: 1), by: [90]))
        let top = try await cache.part(CGRect(x: 0.2, y: 0, width: 0.25, height: 0.25), page: 0, region: .full, fitting: Self.box)
        #expect(PixelProbe.color(of: top.image, atUnit: CGPoint(x: 0.5, y: 0.5)) == .red)
        let bottom = try await cache.part(CGRect(x: 0.2, y: 0.75, width: 0.25, height: 0.25), page: 0, region: .full, fitting: Self.box)
        #expect(PixelProbe.color(of: bottom.image, atUnit: CGPoint(x: 0.5, y: 0.5)) == .blue)
    }

    /// Zooming and panning never fills the cache (ADR 0005).
    @Test func partsAreNotCached() async throws {
        let cache = try makeCache(TestPDF.make(pages: 3))
        _ = try await cache.image(page: 0, region: .full, fitting: Self.box)
        let used = await cache.usedBytes
        let keys = await cache.cachedKeys
        for step in 0..<10 {
            let part = CGRect(x: Double(step) * 0.05, y: 0, width: 0.5, height: 0.5)
            _ = try await cache.part(part, page: 0, region: .full, fitting: Self.box)
        }
        #expect(await cache.usedBytes == used)
        #expect(await cache.cachedKeys == keys)
    }

    @Test func aMissingPageThrows() async throws {
        let cache = try makeCache()
        await #expect(throws: RenderError.pageNotFound) {
            try await cache.part(CGRect(x: 0, y: 0, width: 0.5, height: 0.5), page: 7, region: .full, fitting: Self.box)
        }
    }

    @Test func aCancelledRenderIsDropped() async throws {
        let cache = try makeCache()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await cache.part(CGRect(x: 0, y: 0, width: 0.5, height: 0.5), page: 0, region: .full, fitting: Self.box)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
