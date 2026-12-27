import CoreGraphics
import PencilKit
import SlidePilotCore
import Testing
@testable import SlidePilotRendering

@Suite struct DrawingRendererTests {
    /// A 100 × 100 RGBA bitmap with a top-left origin, like a view's context.
    /// `slideWidth` 1600 gives a 4-px pen; 300 gives a 1-px pen and a 10-px highlighter.
    /// `layers` are drawn one above the other, as a view draws the strokes in progress.
    private func render(_ layers: PageDrawing..., slideWidth: Double = 1600) throws -> [UInt8] {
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
            for layer in layers {
                DrawingRenderer.draw(
                    layer, in: context,
                    mapping: CanvasMapping(canvasWidth: Double(size), canvasHeight: Double(size)),
                    slideWidth: slideWidth
                )
            }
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

    // MARK: Highlighter (#300)

    private func highlight(atY y: Double) -> DrawingStroke {
        DrawingStroke(ink: .highlighter, points: [RelativePoint(x: 0.1, y: y), RelativePoint(x: 0.9, y: y)])
    }

    /// 40 % yellow, premultiplied.
    private let highlighterPixel: [UInt8] = [102, 92, 0, 102]

    @Test func highlighterStrokeIsWideAndTranslucent() throws {
        let pixels = try render(PageDrawing(strokes: [highlight(atY: 0.5)]), slideWidth: 300)
        #expect(pixel(pixels, 50, 50) == highlighterPixel)
        // A 30th of the slide: 10 px, where the pen has 1 px.
        let rows = (0..<100).filter { pixel(pixels, 50, $0)[3] > 50 }
        #expect(rows.count == 10)
        #expect(rows.first == 45)
    }

    /// One opacity per stroke: where a stroke crosses itself it does not get darker.
    @Test func highlighterStrokeThatCrossesItselfKeepsItsOpacity() throws {
        let cross = DrawingStroke(ink: .highlighter, points: [
            RelativePoint(x: 0.2, y: 0.2), RelativePoint(x: 0.8, y: 0.8),
            RelativePoint(x: 0.8, y: 0.2), RelativePoint(x: 0.2, y: 0.8),
        ])
        let pixels = try render(PageDrawing(strokes: [cross]), slideWidth: 300)
        #expect(pixel(pixels, 50, 50) == highlighterPixel)
        #expect(pixel(pixels, 30, 30) == highlighterPixel)
    }

    /// Two strokes on top of each other do get darker, like a real highlighter.
    @Test func twoHighlighterStrokesAddUp() throws {
        let vertical = DrawingStroke(ink: .highlighter, points: [RelativePoint(x: 0.5, y: 0.1), RelativePoint(x: 0.5, y: 0.9)])
        let pixels = try render(PageDrawing(strokes: [highlight(atY: 0.5), vertical]), slideWidth: 300)
        // 1 − 0.6² = 0.64.
        #expect(abs(Int(pixel(pixels, 50, 50)[3]) - 163) <= 1)
    }

    /// Strokes keep the drawing order: a highlighter stroke drawn after a pen stroke tints
    /// it, also while it is in progress, and a pen stroke drawn after it stays pure.
    @Test func highlighterKeepsTheDrawingOrder() throws {
        // The 1-px pen line runs through the middle of row 50.
        let pen = horizontalLine(atY: 0.505, color: .black)
        let above = try render(PageDrawing(strokes: [pen, highlight(atY: 0.5)]), slideWidth: 300)
        let tinted = pixel(above, 50, 50)
        // 40 % yellow over black.
        #expect(abs(Int(tinted[0]) - 102) <= 2 && abs(Int(tinted[1]) - 92) <= 2 && tinted[2] == 0 && tinted[3] == 255)
        #expect(pixel(above, 50, 47) == highlighterPixel)
        let live = try render(PageDrawing(strokes: [pen]), PageDrawing(strokes: [highlight(atY: 0.5)]), slideWidth: 300)
        #expect(pixel(live, 50, 50) == tinted)
        let below = try render(PageDrawing(strokes: [highlight(atY: 0.5), pen]), slideWidth: 300)
        #expect(pixel(below, 50, 50) == [0, 0, 0, 255])
        #expect(pixel(below, 50, 47) == highlighterPixel)
    }

    /// The slide shows through: gray under 40 % yellow, on the remote's slide images too.
    @Test func theSlideShowsThroughAHighlighterStroke() throws {
        let drawing = PageDrawing(strokes: [highlight(atY: 0.5)])
        let image = try #require(DrawingRenderer.composite(drawing, onto: try graySlide(width: 300, height: 100), section: .fullPage))
        let result = try pixels(of: image)
        let center = Array(result[(50 * 300 + 150) * 4..<(50 * 300 + 150) * 4 + 4])
        #expect(abs(Int(center[0]) - 179) <= 2 && abs(Int(center[1]) - 169) <= 2 && abs(Int(center[2]) - 77) <= 2)
        #expect(center[3] == 255)
        // 10 rows of the 300-px image.
        let rows = (0..<100).filter { result[($0 * 300 + 150) * 4 + 2] < 100 }
        #expect(rows.count == 10)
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
        // A line near the top: the image must not come out upside down. A 100-px image gets
        // the 1-px minimum line, so it runs through the middle of row 20.
        let drawing = PageDrawing(strokes: [horizontalLine(atY: 0.205, color: .black)])
        let image = try #require(DrawingRenderer.composite(drawing, onto: slide, section: .fullPage))
        let result = try pixels(of: image)
        #expect(pixel(result, 50, 20) == [0, 0, 0, 255])
        #expect(pixel(result, 50, 80) == [128, 128, 128, 255])
    }

    @Test func compositeWithWhiteCanvasCoversTheSlide() throws {
        let image = try #require(DrawingRenderer.composite(
            PageDrawing(background: .white), onto: try graySlide(), section: .fullPage
        ))
        #expect(pixel(try pixels(of: image), 50, 50) == [255, 255, 255, 255])
    }

    /// Remotes with and without vectors share the cached slide, so it must stay without the
    /// drawing (REM-04, REM-08).
    @Test func compositeLeavesTheSlideItselfUnchanged() throws {
        let slide = try graySlide()
        let before = try pixels(of: slide)
        _ = try #require(DrawingRenderer.composite(PageDrawing(background: .white), onto: slide, section: .fullPage))
        #expect(try pixels(of: slide) == before)
    }

    @Test func compositeOfAnEmptyDrawingKeepsTheSlide() throws {
        let slide = try graySlide()
        let image = DrawingRenderer.composite(PageDrawing(), onto: slide, section: .fullPage)
        #expect(image === slide)
    }

    /// With split notes the image shows the audience half; the strokes map into it (NOTES-02).
    @Test func compositeMapsTheSectionTheImageShows() throws {
        let leftHalf = PageRegion.leftHalf.drawingSection
        // A vertical line at a quarter of the page is in the middle of the left half; the
        // 1-px line runs through the middle of column 50.
        let drawing = PageDrawing(strokes: [
            DrawingStroke(color: .black, points: [RelativePoint(x: 0.2525, y: 0.1), RelativePoint(x: 0.2525, y: 0.9)]),
        ])
        let image = try #require(DrawingRenderer.composite(drawing, onto: try graySlide(), section: leftHalf))
        let result = try pixels(of: image)
        #expect(pixel(result, 50, 50) == [0, 0, 0, 255])
        #expect(pixel(result, 20, 50) == [128, 128, 128, 255])
    }

    /// The rows of column `x` of `image` that a black line covers.
    private func blackRows(in image: CGImage, column x: Int) throws -> Int {
        let result = try pixels(of: image)
        return (0..<image.height).filter { y in
            let index = (y * image.width + x) * 4
            return result[index] == 0 && result[index + 3] == 255
        }.count
    }

    /// The line is a 400th of the image width, like on every surface (DRAW-02): an 8-px line
    /// in a 3200-px image, 2 px in an 800-px image, so it keeps its weight relative to the slide.
    @Test(arguments: [(width: 800, line: 2), (width: 3200, line: 8)])
    func compositeLineFollowsTheImageWidth(width: Int, line: Int) throws {
        let drawing = PageDrawing(strokes: [horizontalLine(atY: 0.5, color: .black)])
        let image = try #require(DrawingRenderer.composite(drawing, onto: try graySlide(width: width, height: 100), section: .fullPage))
        #expect(try blackRows(in: image, column: width / 2) == line)
    }

    /// With split notes the image shows half the page; its own width counts, not the page's.
    @Test func compositeLineFollowsTheWidthOfTheSectionShown() throws {
        let drawing = PageDrawing(strokes: [horizontalLine(atY: 0.5, color: .black)])
        let leftHalf = PageRegion.leftHalf.drawingSection
        let image = try #require(DrawingRenderer.composite(drawing, onto: try graySlide(width: 1600, height: 100), section: leftHalf))
        // The line runs from 0.1 to 0.9 of the page, so it crosses the image's middle.
        #expect(try blackRows(in: image, column: 800) == 4)
    }

    /// A small image still gets the 1-px minimum.
    @Test func compositeLineIsAtLeastOneUnit() throws {
        let drawing = PageDrawing(strokes: [horizontalLine(atY: 0.505, color: .black)])
        let image = try #require(DrawingRenderer.composite(drawing, onto: try graySlide(width: 100, height: 100), section: .fullPage))
        #expect(try blackRows(in: image, column: 50) >= 1)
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

    /// Several devices can draw at once (ADR 0024); the last one is on top.
    @Test func liveStrokesAreDrawnOnTopInOrder() throws {
        let pixels = try render(PageDrawing(strokes: [horizontalLine(atY: 0.2, color: .black)]), PageDrawing(strokes: [
            horizontalLine(atY: 0.2, color: .black), horizontalLine(atY: 0.2, color: .white), horizontalLine(atY: 0.6, color: .black),
        ]))
        #expect(pixel(pixels, 50, 20) == [255, 255, 255, 255])
        #expect(pixel(pixels, 50, 60) == [0, 0, 0, 255])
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
        let pk = PencilKitBridge.pkDrawing(from: drawing, mapping: mapping, pointSize: PencilKitBridge.pointSize(forLineWidth: 2))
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

    @Test(arguments: [1.0, 2.0, 4.8, 12.0])
    func inkingToolIsMonolineAtHalfTheLineWidth(lineWidth: Double) {
        let tool = PencilKitBridge.inkingTool(ink: .pen(.black), lineWidth: lineWidth)
        #expect(tool.ink.inkType == .monoline)
        #expect(abs(tool.width - lineWidth / 2) < 0.0001)
        #expect(PencilKitBridge.pointSize(forLineWidth: lineWidth) == lineWidth / 2 + 2)
    }

    /// The padding measured at one line width gives the point size at every other one, so the
    /// measurement no longer depends on the width the first stroke was drawn with (DRAW-02).
    @Test func measuredPaddingAppliesToEveryLineWidth() {
        let padding = PencilKitBridge.pointPadding(pointSize: 3.5, lineWidth: 3)
        #expect(padding == 2)
        #expect(PencilKitBridge.pointSize(forLineWidth: 4.8, padding: padding) == 4.4)
        #expect(PencilKitBridge.pointSize(forLineWidth: 1, padding: 1.5) == 2)
    }

    /// One test case at a time, across both tests: `PKDrawing.image(from:scale:)` blocks its
    /// thread while PencilKit loads its Metal textures. With several at once, all threads of
    /// the CI runner's pool waited inside PencilKit and `swift test` hung until the job timed
    /// out (#348, and again with a second test of this kind in #300).
    @Suite(.serialized) struct RenderedByPencilKit {
        /// PencilKit draws the stroke in progress; it has to be as wide as `DrawingRenderer` draws
        /// the finished stroke, from the 1 pt minimum to a zoomed audience slide (ADR 0016). Guards the measured PencilKit
        /// relation (point size = tool width + 2, rendered width = 2 × tool width).
        @Test(arguments: [1.0, 2.0, 5.0, 10.0])
        func pencilKitRendersTheLineWidth(lineWidth: Double) throws {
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

        /// PencilKit draws the highlighter stroke in progress like `DrawingRenderer` draws it
        /// afterwards: as wide as asked for and with one opacity, also where the stroke crosses
        /// itself.
        @Test(arguments: [16.0, 34.0, 64.0])
        func pencilKitRendersTheHighlighter(lineWidth: Double) throws {
            let size = PencilKitBridge.pointSize(forLineWidth: lineWidth)
            // Right along y = 100, then back across it.
            let corners = [CGPoint(x: 20, y: 100), CGPoint(x: 180, y: 100), CGPoint(x: 100, y: 180), CGPoint(x: 100, y: 20)]
            var points: [PKStrokePoint] = []
            for (from, to) in zip(corners, corners.dropFirst()) {
                for step in 0..<40 {
                    let t = Double(step) / 40
                    points.append(PKStrokePoint(
                        location: CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t),
                        timeOffset: Double(points.count) / 120, size: CGSize(width: size, height: size),
                        opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2
                    ))
                }
            }
            let ink = PKInk(.monoline, color: PencilKitBridge.platformColor(DrawingInk.highlighter.renderedColor))
            let stroke = PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: Date()))
            let scale = 2.0
            let image = PKDrawing(strokes: [stroke]).image(from: CGRect(x: 0, y: 0, width: 200, height: 200), scale: scale)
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
            func alpha(x: Double, y: Double) -> Double {
                Double(pixels[(Int(y * scale) * width + Int(x * scale)) * 4 + 3]) / 255
            }
            // The width: the rows of a column through the horizontal part, away from the crossing.
            let column = Int(40 * scale)
            let coverage = (0..<height).reduce(0.0) { sum, row in sum + Double(pixels[(row * width + column) * 4 + 3]) / 255 }
            #expect(abs(coverage / scale / StrokeTool.highlighter.opacity - lineWidth) < 0.5)
            // One opacity, also where the stroke crosses itself at (100, 100).
            #expect(abs(alpha(x: 40, y: 100) - 0.4) < 0.01)
            #expect(abs(alpha(x: 100, y: 100) - 0.4) < 0.01)
        }
    }

    // MARK: Highlighter (#300)

    @Test func highlighterToolIsWideTranslucentMonoline() throws {
        let tool = PencilKitBridge.inkingTool(ink: .highlighter, lineWidth: 34)
        #expect(tool.ink.inkType == .monoline)
        #expect(abs(tool.width - 17) < 0.0001)
        let color = try #require(StrokeColor(cgColor: tool.color.cgColor))
        #expect(abs(color.alpha - 0.4) < 0.01)
        #expect(abs(color.red - 1) < 0.01 && abs(color.green - 0.9) < 0.01 && abs(color.blue) < 0.01)
    }

    /// The canvas names the ink its strokes were drawn with, so a highlighter stroke comes
    /// back with its tool and its opaque color, not PencilKit's translucent one.
    @Test func strokesTakeTheInkTheyWereDrawnWith() {
        let pk = PencilKitBridge.pkDrawing(from: drawing, mapping: mapping, pointSize: 4)
        let back = PencilKitBridge.strokes(from: pk, mapping: mapping, ink: .highlighter)
        #expect(back.map(\.tool) == [.highlighter, .highlighter])
        #expect(back.map(\.color) == [.highlighter, .highlighter])
        #expect(PencilKitBridge.strokes(from: pk, mapping: mapping).map(\.tool) == [.pen, .pen])
    }

    @Test func invalidMappingGivesNothing() {
        let empty = CanvasMapping(canvasWidth: 0, canvasHeight: 0)
        #expect(PencilKitBridge.pkDrawing(from: drawing, mapping: empty, pointSize: 4).strokes.isEmpty)
        #expect(PencilKitBridge.strokes(from: PKDrawing(), mapping: empty).isEmpty)
    }
}
