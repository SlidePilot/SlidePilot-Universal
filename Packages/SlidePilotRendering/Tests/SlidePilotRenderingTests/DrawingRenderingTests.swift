import CoreGraphics
import PencilKit
import SlidePilotCore
import Testing
@testable import SlidePilotRendering

@Suite struct DrawingRendererTests {
    /// A 100 × 100 RGBA bitmap with a top-left origin, like a view's context.
    private func render(_ drawing: PageDrawing, liveStroke: DrawingStroke? = nil) throws -> [UInt8] {
        let size = 100
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.translateBy(x: 0, y: CGFloat(size))
            context.scaleBy(x: 1, y: -1)
            DrawingRenderer.draw(
                drawing, liveStroke: liveStroke, in: context,
                mapping: CanvasMapping(canvasWidth: Double(size), canvasHeight: Double(size)),
                lineWidth: 4
            )
        }
        return pixels
    }

    /// RGBA at (x, y), top-left origin.
    private func pixel(_ pixels: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
        let index = (y * 100 + x) * 4
        return Array(pixels[index..<index + 4])
    }

    private func horizontalLine(atY y: Double, color: StrokeColor) -> DrawingStroke {
        DrawingStroke(color: color, points: [RelativePoint(x: 0.1, y: y), RelativePoint(x: 0.9, y: y)])
    }

    @Test func transparentCanvasLeavesTheSlideVisible() throws {
        let pixels = try render(PageDrawing(strokes: [horizontalLine(atY: 0.5, color: .black)]))
        #expect(pixel(pixels, 50, 10) == [0, 0, 0, 0])
        #expect(pixel(pixels, 50, 50) == [0, 0, 0, 255])
    }

    @Test func whiteCanvasCoversTheSlide() throws {
        let pixels = try render(PageDrawing(strokes: [horizontalLine(atY: 0.5, color: .black)], background: .white))
        #expect(pixel(pixels, 50, 10) == [255, 255, 255, 255])
        #expect(pixel(pixels, 50, 50) == [0, 0, 0, 255])
    }

    // MARK: Remote slide images (REM-04)

    /// A gray `width` × `height` slide image.
    private func graySlide(width: Int = 100, height: Int = 100) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    /// RGBA pixels of `image`, top row first.
    private func pixels(of image: CGImage) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels
    }

    @Test func compositeDrawsTheStrokesOnTheSlideTopDown() throws {
        let slide = try graySlide()
        // A line near the top: the image must not come out upside down.
        let drawing = PageDrawing(strokes: [horizontalLine(atY: 0.2, color: .black)])
        let image = try #require(DrawingRenderer.composite(drawing, onto: slide, section: .fullPage, pageSize: CGSize(width: 100, height: 100)))
        let result = try pixels(of: image)
        #expect(pixel(result, 50, 20) == [0, 0, 0, 255])
        #expect(pixel(result, 50, 80) == [128, 128, 128, 255])
    }

    @Test func compositeWithWhiteCanvasCoversTheSlide() throws {
        let image = try #require(DrawingRenderer.composite(
            PageDrawing(background: .white), onto: try graySlide(), section: .fullPage, pageSize: CGSize(width: 100, height: 100)
        ))
        #expect(pixel(try pixels(of: image), 50, 50) == [255, 255, 255, 255])
    }

    @Test func compositeOfAnEmptyDrawingKeepsTheSlide() throws {
        let slide = try graySlide()
        let image = DrawingRenderer.composite(PageDrawing(), onto: slide, section: .fullPage, pageSize: CGSize(width: 100, height: 100))
        #expect(image === slide)
    }

    /// With split notes the image shows the audience half; the strokes map into it (NOTES-02).
    @Test func compositeMapsTheSectionTheImageShows() throws {
        let leftHalf = PageRegion.leftHalf.drawingSection
        // A vertical line at a quarter of the page is in the middle of the left half.
        let drawing = PageDrawing(strokes: [
            DrawingStroke(color: .black, points: [RelativePoint(x: 0.25, y: 0.1), RelativePoint(x: 0.25, y: 0.9)]),
        ])
        let image = try #require(DrawingRenderer.composite(drawing, onto: try graySlide(), section: leftHalf, pageSize: CGSize(width: 200, height: 100)))
        let result = try pixels(of: image)
        #expect(pixel(result, 50, 50) == [0, 0, 0, 255])
        #expect(pixel(result, 20, 50) == [128, 128, 128, 255])
    }

    /// The line is 2 pt on the page, so a bigger image gets a proportionally thicker line.
    @Test func compositeScalesTheLineWithTheImage() throws {
        let drawing = PageDrawing(strokes: [horizontalLine(atY: 0.5, color: .black)])
        // A 25-pt page in a 100-px image: 4 px per point, an 8-px line.
        let image = try #require(DrawingRenderer.composite(drawing, onto: try graySlide(), section: .fullPage, pageSize: CGSize(width: 25, height: 25)))
        let result = try pixels(of: image)
        #expect(pixel(result, 50, 47) == [0, 0, 0, 255])
        #expect(pixel(result, 50, 52) == [0, 0, 0, 255])
        #expect(pixel(result, 50, 40) == [128, 128, 128, 255])
    }

    // A stroke that cannot be drawn does not stop the following ones.
    @Test func emptyStrokeDoesNotStopLaterStrokes() throws {
        let drawing = PageDrawing(strokes: [
            DrawingStroke(color: .black, points: []),
            horizontalLine(atY: 0.5, color: .white),
        ])
        let pixels = try render(drawing)
        #expect(pixel(pixels, 50, 50) == [255, 255, 255, 255])
    }

    @Test func liveStrokeIsDrawnOnTop() throws {
        let pixels = try render(PageDrawing(), liveStroke: horizontalLine(atY: 0.2, color: .white))
        #expect(pixel(pixels, 50, 20) == [255, 255, 255, 255])
    }

    @Test func singlePointIsADot() throws {
        let dot = DrawingStroke(color: .black, points: [RelativePoint(x: 0.5, y: 0.5)])
        #expect(DrawingRenderer.path(of: dot, mapping: CanvasMapping(canvasWidth: 10, canvasHeight: 10)) != nil)
        let pixels = try render(PageDrawing(strokes: [dot]))
        #expect(pixel(pixels, 50, 50)[3] == 255)
    }

    @Test func colorRoundTripsThroughCGColor() {
        for preset in StrokeColor.presets {
            let back = StrokeColor(cgColor: preset.cgColor)
            #expect(back?.matchingPreset() == preset)
        }
    }

    @Test func regionSections() {
        #expect(PageRegion.full.drawingSection == .fullPage)
        #expect(PageRegion.rightHalf.drawingSection == RelativeRect(x: 0.5, y: 0, width: 0.5, height: 1))
        #expect(PageRegion.bottomHalf.drawingSection == RelativeRect(x: 0, y: 0.5, width: 1, height: 0.5))
    }
}

@Suite struct PencilKitBridgeTests {
    private let drawing = PageDrawing(strokes: [
        DrawingStroke(color: .magenta, points: [
            RelativePoint(x: 0.6, y: 0.2), RelativePoint(x: 0.7, y: 0.25), RelativePoint(x: 0.8, y: 0.4),
        ]),
        DrawingStroke(color: .orange, points: [RelativePoint(x: 0.9, y: 0.9), RelativePoint(x: 0.95, y: 0.5)]),
    ])

    // The canvas shows the right half of a split-notes page (DRAW-02).
    private let mapping = CanvasMapping(
        section: RelativeRect(x: 0.5, y: 0, width: 0.5, height: 1), canvasWidth: 512, canvasHeight: 768
    )

    @Test func roundTripKeepsColorsAndEndPoints() throws {
        let pk = PencilKitBridge.pkDrawing(from: drawing, mapping: mapping, pointSize: PencilKitBridge.defaultPointSize)
        #expect(pk.strokes.count == 2)
        let back = PencilKitBridge.strokes(from: pk, mapping: mapping)
        #expect(back.map(\.color) == [.magenta, .orange])
        for (original, converted) in zip(drawing.strokes, back) {
            let first = try #require(converted.points.first)
            let last = try #require(converted.points.last)
            #expect(abs(first.x - original.points[0].x) < 0.002)
            #expect(abs(first.y - original.points[0].y) < 0.002)
            #expect(abs(last.x - original.points.last!.x) < 0.002)
            #expect(abs(last.y - original.points.last!.y) < 0.002)
            // Sampled along the curve: never fewer points than drawn.
            #expect(converted.points.count >= original.points.count)
            // All points stay in the section that the canvas shows.
            #expect(converted.points.allSatisfy { $0.x >= 0.5 - 0.002 })
        }
    }

    @Test func rebuiltStrokesUseThePointSize() throws {
        let pk = PencilKitBridge.pkDrawing(from: drawing, mapping: mapping, pointSize: 4)
        let size = try #require(pk.strokes.first?.path.first?.size)
        #expect(size == CGSize(width: 4, height: 4))
    }

    @Test(arguments: [1.0, 2.5, 5.0])
    func inkingToolIsMonolineAtHalfTheLineWidth(zoom: Double) {
        let lineWidth = PageDrawing.lineWidth * zoom
        let tool = PencilKitBridge.inkingTool(color: .black, lineWidth: lineWidth)
        #expect(tool.ink.inkType == .monoline)
        #expect(abs(tool.width - lineWidth / 2) < 0.0001)
        #expect(PencilKitBridge.pointSize(forLineWidth: lineWidth) == lineWidth / 2 + 2)
        #expect(PencilKitBridge.defaultPointSize == 3)
    }

    /// PencilKit draws the stroke in progress; it has to be as wide as `DrawingRenderer` draws
    /// the finished stroke, at 100 % and zoomed (ADR 0016). Guards the measured PencilKit
    /// relation (point size = tool width + 2, rendered width = 2 × tool width).
    ///
    /// Serialized: `PKDrawing.image(from:scale:)` blocks its thread while PencilKit loads its
    /// Metal textures. With three cases at once, all three threads of the CI runner's pool
    /// waited inside PencilKit (two for its resource queue, one for a texture load that never
    /// finished) and `swift test` hung until the job timed out (#348). One at a time passes.
    @Test(.serialized, arguments: [1.0, 2.5, 5.0])
    func pencilKitRendersTheLineWidth(zoom: Double) throws {
        let lineWidth = PageDrawing.lineWidth * zoom
        let size = PencilKitBridge.pointSize(forLineWidth: lineWidth)
        let points = (0...80).map { i in
            PKStrokePoint(
                location: CGPoint(x: 10 + Double(i), y: 50), timeOffset: Double(i) / 120,
                size: CGSize(width: size, height: size), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2
            )
        }
        let stroke = PKStroke(ink: PKInk(.monoline, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        let scale = 4.0
        let image = PKDrawing(strokes: [stroke]).image(from: CGRect(x: 0, y: 0, width: 100, height: 100), scale: scale)
        #if os(macOS)
        let cgImage = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #else
        let cgImage = try #require(image.cgImage)
        #endif
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        // The coverage of one pixel column in the middle of the stroke is its width.
        let column = width / 2
        let coverage = (0..<height).reduce(0.0) { sum, row in sum + Double(pixels[(row * width + column) * 4 + 3]) / 255 }
        #expect(abs(coverage / scale - lineWidth) < 0.25)
    }

    @Test func invalidMappingGivesNothing() {
        let empty = CanvasMapping(canvasWidth: 0, canvasHeight: 0)
        #expect(PencilKitBridge.pkDrawing(from: drawing, mapping: empty, pointSize: 4).strokes.isEmpty)
        #expect(PencilKitBridge.strokes(from: PKDrawing(), mapping: empty).isEmpty)
    }
}
