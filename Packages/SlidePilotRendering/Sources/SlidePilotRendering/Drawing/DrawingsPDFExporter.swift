import CoreGraphics
import Foundation
import PDFKit
import SlidePilotCore

#if canImport(AppKit)
import AppKit
private typealias PlatformColor = NSColor
private typealias PlatformBezierPath = NSBezierPath
#else
import UIKit
private typealias PlatformColor = UIColor
private typealias PlatformBezierPath = UIBezierPath
#endif

public enum DrawingsPDFExportError: Error, Sendable, Equatable {
    /// The PDF could not be opened or is locked.
    case unreadablePDF
    /// PDFKit could not write the copy.
    case writeFailed
}

/// Writes a copy of a PDF with the drawings as annotations (DRAW-10).
///
/// Every stroke becomes one ink annotation, so the drawings stay editable
/// in other PDF apps, and the crop box of every page is reset to its media box (the app shows
/// the media box). The line width follows the width of the page section the canvas covered,
/// like on screen (DRAW-02). A highlighter stroke is a wide translucent ink annotation
/// below the pen strokes (#300).
///
/// Every slide has two canvases (DRAW-04, #297). The strokes on the slide go onto its page.
/// A white canvas with strokes becomes an extra page right after it: a copy of the slide
/// covered by a white square annotation, with the canvas strokes on top. So nothing drawn
/// is lost, whichever canvas was visible at the export.
public enum DrawingsPDFExporter {
    /// The copy of `pdf` with `drawings` (by page index) on its pages, plus a page for each
    /// white canvas with strokes. Drawings of pages the PDF does not have are left out.
    ///
    /// `section` is the part of each page the canvas covered (split notes, DRAW-02); a white
    /// canvas covers only that part.
    public static func export(
        pdf: Data,
        drawings: [Int: PageDrawing],
        section: RelativeRect = .fullPage
    ) throws(DrawingsPDFExportError) -> Data {
        guard let document = PDFDocument(data: pdf), !document.isLocked else { throw .unreadablePDF }
        // Canvas pages come from a second copy: `PDFPage.copy()` shares its annotations with
        // the original page.
        var canvasSource: PDFDocument?
        // Where slide `index` is in the copy: after the canvas pages inserted before it.
        var target = -1
        for index in 0..<document.pageCount {
            target += 1
            guard let page = document.page(at: target) else { continue }
            let mediaBox = page.bounds(for: .mediaBox)
            page.setBounds(mediaBox, for: .cropBox)
            guard let drawing = drawings[index], !drawing.isEmpty else { continue }
            let mapping = ExportMapping(mediaBox: mediaBox, rotation: page.rotation)
            let slideWidth = mapping.displayedSize.width * section.width
            let canvasStrokes = drawing.strokes(on: .white)
            if !canvasStrokes.isEmpty {
                if canvasSource == nil {
                    canvasSource = PDFDocument(data: pdf)
                }
                guard let canvasPage = canvasSource?.page(at: index) else { throw .writeFailed }
                canvasPage.setBounds(mediaBox, for: .cropBox)
                canvasPage.addAnnotation(whiteCanvas(covering: mapping.pageRect(section)))
                add(canvasStrokes, to: canvasPage, mapping: mapping, slideWidth: slideWidth)
                target += 1
                document.insert(canvasPage, at: target)
            }
            add(drawing.strokes(on: .transparent), to: page, mapping: mapping, slideWidth: slideWidth)
        }
        guard let data = document.dataRepresentation() else { throw .writeFailed }
        return data
    }

    /// The copy for a canvas shown over `region` of each page: the audience half with split
    /// notes, where a white canvas must leave the notes half visible.
    public static func export(
        pdf: Data,
        drawings: [Int: PageDrawing],
        region: PageRegion
    ) throws(DrawingsPDFExportError) -> Data {
        try export(pdf: pdf, drawings: drawings, section: region.drawingSection)
    }

    /// Highlighter strokes first, so they lie below the pen strokes like on screen (#300);
    /// each stroke as wide as its tool draws it on a slide `slideWidth` wide.
    private static func add(_ strokes: [DrawingStroke], to page: PDFPage, mapping: ExportMapping, slideWidth: Double) {
        for stroke in DrawingStroke.stacked(strokes) {
            let lineWidth = PageDrawing.lineWidth(of: stroke.tool, slideWidth: slideWidth)
            if let annotation = ink(stroke, mapping: mapping, lineWidth: lineWidth) {
                page.addAnnotation(annotation)
            }
        }
    }

    private static func whiteCanvas(covering rect: CGRect) -> PDFAnnotation {
        let annotation = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
        let white = PlatformColor(red: 1, green: 1, blue: 1, alpha: 1)
        annotation.color = white
        annotation.interiorColor = white
        let border = PDFBorder()
        border.lineWidth = 0
        annotation.border = border
        annotation.shouldPrint = true
        return annotation
    }

    private static func ink(_ stroke: DrawingStroke, mapping: ExportMapping, lineWidth: Double) -> PDFAnnotation? {
        guard let first = stroke.points.first else { return nil }
        // Ink paths are relative to the annotation's origin; the annotation covers the page.
        let bounds = mapping.mediaBox
        let path = PlatformBezierPath()
        let start = mapping.pagePoint(first, relativeTo: bounds.origin)
        path.move(to: start)
        if stroke.points.count == 1 {
            // A tap is a dot, like on screen.
            path.addLineTo(start)
        }
        for point in stroke.points.dropFirst() {
            path.addLineTo(mapping.pagePoint(point, relativeTo: bounds.origin))
        }
        let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        // A highlighter stroke is a translucent ink annotation (#300).
        let color = stroke.renderedColor
        annotation.color = PlatformColor(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
        let border = PDFBorder()
        border.lineWidth = lineWidth
        annotation.border = border
        annotation.shouldPrint = true
        annotation.add(path)
        return annotation
    }
}

/// Maps relative points of the displayed page (top-left origin, `/Rotate` applied, DRAW-02)
/// to PDF page space (bottom-left origin of the unrotated media box).
struct ExportMapping {
    let mediaBox: CGRect
    let rotation: Int

    init(mediaBox: CGRect, rotation: Int) {
        self.mediaBox = mediaBox
        self.rotation = ((rotation % 360) + 360) % 360
    }

    /// The page's size as displayed, after `/Rotate`.
    var displayedSize: CGSize {
        PageGeometry.displayedSize(mediaBox: mediaBox, rotation: rotation)
    }

    /// `point` in page space.
    func pagePoint(_ point: RelativePoint) -> CGPoint {
        pagePoint(point, relativeTo: .zero)
    }

    /// `point` in page space, minus `origin`.
    func pagePoint(_ point: RelativePoint, relativeTo origin: CGPoint) -> CGPoint {
        let size = displayedSize
        // In the displayed page with a bottom-left origin.
        let dx = point.x * size.width
        let dy = (1 - point.y) * size.height
        let width = mediaBox.width
        let height = mediaBox.height
        // `/Rotate` turns the page clockwise for display; undo that turn.
        let unrotated = switch rotation {
        case 90: CGPoint(x: width - dy, y: dx)
        case 180: CGPoint(x: width - dx, y: height - dy)
        case 270: CGPoint(x: dy, y: height - dx)
        default: CGPoint(x: dx, y: dy)
        }
        return CGPoint(
            x: mediaBox.minX + unrotated.x - origin.x,
            y: mediaBox.minY + unrotated.y - origin.y
        )
    }

    /// `rect` (relative, displayed) in page space.
    func pageRect(_ rect: RelativeRect) -> CGRect {
        let a = pagePoint(RelativePoint(x: rect.x, y: rect.y))
        let b = pagePoint(RelativePoint(x: rect.x + rect.width, y: rect.y + rect.height))
        return CGRect(
            x: min(a.x, b.x), y: min(a.y, b.y),
            width: abs(a.x - b.x), height: abs(a.y - b.y)
        )
    }
}

private extension PlatformBezierPath {
    func addLineTo(_ point: CGPoint) {
        #if canImport(AppKit)
        line(to: point)
        #else
        addLine(to: point)
        #endif
    }
}
