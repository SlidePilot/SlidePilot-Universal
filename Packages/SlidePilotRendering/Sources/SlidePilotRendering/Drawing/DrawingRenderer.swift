import CoreGraphics
import SlidePilotCore

/// Draws a `PageDrawing` with Core Graphics (ADR 0016). Used by every read-only view
/// (presentation, next-slide preview, thumbnails) and by the Mac drawing layer.
public enum DrawingRenderer {
    /// Draws the background, the strokes and, above them, the strokes in progress. `context`
    /// must have a top-left origin and the size of the mapping's canvas. `slideWidth` is the
    /// width of the unzoomed slide on this surface and `scale` its zoom; each stroke's tool
    /// gives its width from them (`PageDrawing.lineWidth(of:slideWidth:)`, DRAW-02). Every
    /// stroke lies where it was drawn, so a highlighter stroke over a pen stroke tints it
    /// (#300). Strokes that cannot be drawn are skipped; the others are still drawn.
    public static func draw(
        _ drawing: PageDrawing,
        liveStrokes: [DrawingStroke] = [],
        in context: CGContext,
        mapping: CanvasMapping,
        slideWidth: Double,
        scale: Double = 1
    ) {
        guard mapping.isValid else { return }
        if drawing.background == .white {
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: mapping.canvasWidth, height: mapping.canvasHeight))
        }
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for stroke in drawing.strokes + liveStrokes {
            context.setLineWidth(PageDrawing.lineWidth(of: stroke.tool, slideWidth: slideWidth) * scale)
            draw(stroke, in: context, mapping: mapping)
        }
        context.restoreGState()
    }

    /// `slide` with `drawing` on top, for the remote's slide images (REM-04). `section` is the
    /// part of the page the image shows. The image is the slide, so the line follows its width
    /// like on every other surface (DRAW-02). Returns `slide` unchanged for an empty drawing,
    /// `nil` if no bitmap can be made.
    public static func composite(_ drawing: PageDrawing, onto slide: CGImage, section: RelativeRect) -> CGImage? {
        guard !drawing.isEmpty else { return slide }
        let width = slide.width, height = slide.height
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(slide, in: bounds)
        // `draw(_:in:mapping:)` expects a top-left origin.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        draw(
            drawing, in: context,
            mapping: CanvasMapping(section: section, canvasWidth: Double(width), canvasHeight: Double(height)),
            slideWidth: Double(width)
        )
        return context.makeImage()
    }

    /// The path of one stroke on the canvas, `nil` for a stroke without points. A single
    /// point (a tap) becomes a dot.
    public static func path(of stroke: DrawingStroke, mapping: CanvasMapping) -> CGPath? {
        guard mapping.isValid, let first = stroke.points.first else { return nil }
        let path = CGMutablePath()
        path.move(to: mapping.canvasPoint(first))
        if stroke.points.count == 1 {
            path.addLine(to: mapping.canvasPoint(first))
        }
        for point in stroke.points.dropFirst() {
            path.addLine(to: mapping.canvasPoint(point))
        }
        return path
    }

    private static func draw(_ stroke: DrawingStroke, in context: CGContext, mapping: CanvasMapping) {
        guard let path = path(of: stroke, mapping: mapping) else { return }
        context.addPath(path)
        context.setStrokeColor(stroke.renderedColor.cgColor)
        context.strokePath()
    }
}

extension CanvasMapping {
    /// `canvas(_:)` as a `CGPoint`.
    public func canvasPoint(_ point: RelativePoint) -> CGPoint {
        let p = canvas(point)
        return CGPoint(x: p.x, y: p.y)
    }
}

extension DrawingStroke {
    /// The color the stroke is drawn in: its color at its tool's opacity (#300).
    public var renderedColor: StrokeColor {
        var rendered = color
        rendered.alpha *= tool.opacity
        return rendered
    }
}

extension DrawingInk {
    /// The color a stroke of this ink is drawn in.
    public var renderedColor: StrokeColor {
        DrawingStroke(ink: self).renderedColor
    }
}

extension StrokeColor {
    public var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    /// The color in sRGB, `nil` if it cannot be converted.
    public init?(cgColor: CGColor) {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
              let c = converted.components, c.count >= 4
        else { return nil }
        self.init(red: c[0], green: c[1], blue: c[2], alpha: c[3])
    }
}

extension PageRegion {
    /// The part of the page a canvas over this region shows (DRAW-02).
    public var drawingSection: RelativeRect {
        let rect = unitRect
        return RelativeRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    }
}
