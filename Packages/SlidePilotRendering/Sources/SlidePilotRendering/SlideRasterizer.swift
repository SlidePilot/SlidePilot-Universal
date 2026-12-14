import CoreGraphics
import Foundation
import PDFKit

/// A rendered page region. `CGImage` is immutable, so the value can cross actors.
public struct RenderedSlide: Sendable {
    public let image: CGImage
    public let pageIndex: Int
    public let region: PageRegion

    public var pixelSize: PixelSize {
        PixelSize(width: image.width, height: image.height)
    }

    /// Memory the cache charges for this image. Counted by the cache itself, because
    /// Core Graphics image memory does not show up in the process footprint (ADR 0005).
    var byteCount: Int { image.bytesPerRow * image.height }
}

/// The visible part of a zoomed page region (PRE-03).
public struct RenderedSlidePart: Sendable {
    public let image: CGImage
    public let pageIndex: Int
    public let region: PageRegion
    /// What the image shows, as a fraction of the region with the origin top left.
    public let part: CGRect
}

public enum RenderError: Error, Sendable, Equatable {
    case pageNotFound
    case renderFailed
}

/// Renders pages of its own `PDFDocument`.
///
/// Every worker opens the PDF data itself and keeps it for the session, so no `PDFPage`
/// is ever shared between threads. The region is selected with a transform instead of
/// changing the crop box. Pages are changed only in memory, and only by this actor, which
/// owns the document: sticky notes are hidden before a page is first drawn (NOTES-15).
actor SlideRasterizer {
    private let data: Data
    /// Opened on the first render, so creating a cache costs nothing until it is used.
    private lazy var document: PDFDocument? = PDFDocument(data: data)
    /// Pages whose sticky notes are already hidden (NOTES-15).
    private var pagesWithoutNotes: Set<Int> = []

    init(data: Data) {
        self.data = data
    }

    /// The links on page `index` (NAV-05); empty if the page does not exist.
    func links(page index: Int) -> [SlideLink] {
        guard let document, let page = document.page(at: index) else { return [] }
        return LinkExtractor.links(on: page, in: document)
    }

    /// The movies on page `index` (NAV-07); empty if the page does not exist.
    func movies(page index: Int) -> [ExtractedMovie] {
        guard let page = document?.page(at: index) else { return [] }
        return MovieExtractor.movies(on: page)
    }

    /// The files of all `\movie` annotations and `run:` links, in page order, each once.
    /// Videos stored inside the PDF are left out: they need no folder access (#142).
    func linkedFileReferences() -> [String] {
        guard let document else { return [] }
        var references: [String] = []
        for index in 0..<document.pageCount {
            guard let pageRef = document.page(at: index)?.pageRef else { continue }
            for entry in RawAnnotationReader.entries(of: pageRef) {
                let reference: String
                switch entry.kind {
                case .movie(_, _, embedded: .some): continue
                case .movie(let file, _, embedded: nil), .launch(let file): reference = file
                }
                if !references.contains(reference) { references.append(reference) }
            }
        }
        return references
    }

    /// Renders `region` of page `index`, aspect-fitted into `box`, on a white background.
    func render(page index: Int, region: PageRegion, fitting box: PixelSize) throws -> RenderedSlide {
        let image = try renderImage(page: index, region: region, part: PageRegion.full.unitRect, fitting: box)
        return RenderedSlide(image: image, pageIndex: index, region: region)
    }

    /// Renders only `part` of `region`, a fraction of the region with the origin top left
    /// (PRE-03).
    func render(page index: Int, region: PageRegion, part: CGRect, fitting box: PixelSize) throws -> RenderedSlidePart {
        let image = try renderImage(page: index, region: region, part: part, fitting: box)
        return RenderedSlidePart(image: image, pageIndex: index, region: region, part: part)
    }

    private func renderImage(page index: Int, region: PageRegion, part: CGRect, fitting box: PixelSize) throws -> CGImage {
        // Queued jobs for pages the presenter has left are cancelled before they start.
        try Task.checkCancellation()
        guard let page = document?.page(at: index) else { throw RenderError.pageNotFound }
        if pagesWithoutNotes.insert(index).inserted {
            page.hideTextNotes()
        }

        let mediaBox = page.bounds(for: .mediaBox)
        let rotation = page.rotation
        let displayedSize = PageGeometry.displayedSize(mediaBox: mediaBox, rotation: rotation)
        let regionRect = PageGeometry.rect(of: part, in: PageGeometry.regionRect(region, displayedSize: displayedSize))
        let pixels = box.aspectFit(regionRect.size)

        // PDFKit autoreleases objects that keep the bitmap alive; without a pool per
        // render, discarded renders piled up to 1.4 GiB in the #8 measurements.
        let image: CGImage? = autoreleasepool {
            guard let context = CGContext(
                data: nil,
                width: pixels.width,
                height: pixels.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else { return nil }

            context.interpolationQuality = .high
            // PDF pages are drawn on paper white, whatever the app's appearance.
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))

            context.scaleBy(
                x: CGFloat(pixels.width) / regionRect.width,
                y: CGFloat(pixels.height) / regionRect.height
            )
            context.translateBy(x: -regionRect.minX, y: -regionRect.minY)
            // PDFKit applies the page's rotation and box origin itself and draws the
            // rotated media box into (0, 0, displayed width, displayed height).
            page.draw(with: .mediaBox, to: context)
            return context.makeImage()
        }
        guard let image else { throw RenderError.renderFailed }
        return image
    }
}
