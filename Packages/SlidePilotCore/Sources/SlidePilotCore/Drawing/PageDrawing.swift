/// A point relative to the displayed page (after `/Rotate`): (0, 0) is the top-left corner,
/// (1, 1) the bottom-right corner. Independent of view size and platform (DRAW-02).
public struct RelativePoint: Sendable, Hashable, Codable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// A rectangle in relative page coordinates, e.g. the half of a split-notes page that a
/// canvas shows.
public struct RelativeRect: Sendable, Hashable, Codable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static let fullPage = RelativeRect(x: 0, y: 0, width: 1, height: 1)
}

/// sRGB color of a stroke.
public struct StrokeColor: Sendable, Hashable, Codable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    // The six preset colors of the old drawing toolbar (DRAW-03, `DrawingToolbar.swift:23-28`).
    public static let black = StrokeColor(red: 0, green: 0, blue: 0)
    public static let white = StrokeColor(red: 1, green: 1, blue: 1)
    public static let blue = StrokeColor(red: 0.07, green: 0.55, blue: 0.82)
    public static let green = StrokeColor(red: 0.18, green: 0.76, blue: 0.12)
    public static let magenta = StrokeColor(red: 0.72, green: 0.18, blue: 0.45)
    public static let orange = StrokeColor(red: 1.0, green: 0.67, blue: 0.0)

    /// The one color of the highlighter (#300). Opaque here; the tool sets the opacity.
    public static let highlighter = StrokeColor(red: 1.0, green: 0.9, blue: 0.0)

    /// In the old toolbar's order.
    public static let presets: [StrokeColor] = [.black, .white, .blue, .green, .magenta, .orange]

    /// The preset this color is closest to within `tolerance` per channel, if any. Colors that
    /// went through a platform color (e.g. PencilKit) come back with small rounding errors.
    public func matchingPreset(tolerance: Double = 1.5 / 255) -> StrokeColor? {
        Self.presets.first { preset in
            abs(preset.red - red) <= tolerance && abs(preset.green - green) <= tolerance
                && abs(preset.blue - blue) <= tolerance && abs(preset.alpha - alpha) <= tolerance
        }
    }
}

/// What a stroke is drawn with; it sets the stroke's width and opacity (#300).
public enum StrokeTool: String, Sendable, Hashable, CaseIterable {
    /// A thin opaque line (DRAW-02).
    case pen
    /// A wide translucent line that leaves the text below readable.
    case highlighter

    /// How opaque a stroke is drawn. One value per stroke: a stroke that crosses itself does
    /// not get darker there, two strokes on top of each other do.
    public var opacity: Double {
        switch self {
        case .pen: 1
        case .highlighter: 0.4
        }
    }
}

/// One entry of the color list (DRAW-03): a pen in one of the preset colors, or the
/// highlighter in its one color.
public struct DrawingInk: Sendable, Hashable {
    public let tool: StrokeTool
    public let color: StrokeColor

    public static func pen(_ color: StrokeColor) -> DrawingInk {
        DrawingInk(tool: .pen, color: color)
    }

    public static let highlighter = DrawingInk(tool: .highlighter, color: .highlighter)

    /// The list's entries in order: the six pen colors, then the highlighter.
    public static let choices: [DrawingInk] = StrokeColor.presets.map(DrawingInk.pen) + [.highlighter]

    fileprivate init(tool: StrokeTool, color: StrokeColor) {
        self.tool = tool
        self.color = color
    }
}

/// One line drawn without lifting the pen.
public struct DrawingStroke: Sendable, Hashable {
    public var color: StrokeColor
    public var points: [RelativePoint]
    public var tool: StrokeTool

    public init(color: StrokeColor, points: [RelativePoint] = [], tool: StrokeTool = .pen) {
        self.color = color
        self.points = points
        self.tool = tool
    }

    public init(ink: DrawingInk, points: [RelativePoint] = []) {
        self.init(color: ink.color, points: points, tool: ink.tool)
    }
}

// MARK: Stored form of a stroke (ADR 0012, #300)

extension DrawingStroke {
    /// The name of `tool` in stored and sent strokes; `nil` for the pen, which has no field.
    public var storedToolName: String? {
        tool == .pen ? nil : tool.rawValue
    }

    /// The color as stored and sent. A highlighter stroke is fully transparent there: app
    /// versions before the highlighter draw every stroke as a thin line in its stored color,
    /// so they show nothing for it, and they keep it when they save, since color and points
    /// round-trip.
    public var storedColor: StrokeColor {
        var stored = color
        if tool == .highlighter {
            stored.alpha = 0
        }
        return stored
    }

    /// A stroke from its stored form. `toolName` is missing for a pen stroke and after an
    /// earlier app version saved the stroke; a fully transparent color then still tells a
    /// highlighter stroke, since a pen is never transparent. An unknown tool name (from a
    /// later version) is read the same way.
    public init(storedColor: StrokeColor, points: [RelativePoint], toolName: String?) {
        let tool = toolName.flatMap(StrokeTool.init(rawValue:)) ?? (storedColor.alpha == 0 ? .highlighter : .pen)
        var color = storedColor
        if tool == .highlighter {
            color.alpha = 1
        }
        self.init(color: color, points: points, tool: tool)
    }
}

extension DrawingInk {
    /// The ink of a stroke.
    public init(of stroke: DrawingStroke) {
        self.init(tool: stroke.tool, color: stroke.color)
    }

    /// The color that stands for this ink where only a color is stored or sent (the remote
    /// protocol, the sync record): see `DrawingStroke.storedColor`.
    public var storedColor: StrokeColor { DrawingStroke(ink: self).storedColor }

    /// The ink a stored or sent color stands for; a fully transparent one is the highlighter.
    public init(storedColor: StrokeColor) {
        self.init(of: DrawingStroke(storedColor: storedColor, points: [], toolName: nil))
    }
}

extension DrawingStroke: Codable {
    private enum CodingKeys: String, CodingKey {
        case color, points, tool
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            storedColor: try container.decode(StrokeColor.self, forKey: .color),
            points: try container.decode([RelativePoint].self, forKey: .points),
            toolName: try container.decodeIfPresent(String.self, forKey: .tool)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(storedColor, forKey: .color)
        try container.encode(points, forKey: .points)
        try container.encodeIfPresent(storedToolName, forKey: .tool)
    }
}

/// What lies below the strokes (DRAW-04).
public enum CanvasBackground: String, Sendable, Hashable, Codable, CaseIterable {
    /// The slide shows through.
    case transparent
    /// A white sheet covers the slide.
    case white
}

/// The drawing of one page (DRAW-02). A value type, so undo keeps snapshots.
///
/// Each page has two canvases, the slide and the white canvas, each with its own strokes
/// (DRAW-04, #297). `background` names the visible one; `strokes` are its strokes and
/// `hiddenStrokes` those of the other canvas, kept until it is shown again.
public struct PageDrawing: Sendable, Hashable {
    /// The strokes of the visible canvas.
    public var strokes: [DrawingStroke]
    /// The visible canvas.
    public var background: CanvasBackground
    /// The strokes of the canvas that is not visible.
    public var hiddenStrokes: [DrawingStroke]

    /// The slide width per point of line width (DRAW-02).
    public static let slideWidthPerLineWidth = 400.0

    /// The narrowest line, in points.
    public static let minimumLineWidth = 1.0

    /// The line width for a slide `slideWidth` wide, in the units of `slideWidth` (DRAW-02):
    /// a 400th of the slide, at least 1 pt. So a drawing has the same weight relative to the
    /// slide on every surface, from an iPhone to the audience's display, about the stem weight
    /// of Beamer body text. `slideWidth` is the unzoomed width of the part of the page the
    /// surface shows (the audience half with split notes); zoom multiplies the result.
    public static func lineWidth(slideWidth: Double) -> Double {
        max(slideWidth / slideWidthPerLineWidth, minimumLineWidth)
    }

    /// The slide width per point of highlighter width (#300).
    public static let slideWidthPerHighlighterWidth = 30.0

    /// The width of a stroke drawn with `tool` on a slide `slideWidth` wide. The highlighter
    /// is a 30th of the slide, about one line of Beamer body text; it needs no minimum.
    public static func lineWidth(of tool: StrokeTool, slideWidth: Double) -> Double {
        switch tool {
        case .pen: lineWidth(slideWidth: slideWidth)
        case .highlighter: slideWidth / slideWidthPerHighlighterWidth
        }
    }

    public init(
        strokes: [DrawingStroke] = [], background: CanvasBackground = .transparent, hiddenStrokes: [DrawingStroke] = []
    ) {
        self.strokes = strokes
        self.background = background
        self.hiddenStrokes = hiddenStrokes
    }

    /// Nothing to show or keep: no strokes on either canvas, and the slide is visible.
    public var isEmpty: Bool { strokes.isEmpty && hiddenStrokes.isEmpty && background == .transparent }

    /// The strokes of `canvas`, visible or not.
    public func strokes(on canvas: CanvasBackground) -> [DrawingStroke] {
        canvas == background ? strokes : hiddenStrokes
    }

    /// Removes the strokes of the visible canvas; the other canvas keeps its strokes
    /// (DRAW-04, there is no stroke eraser).
    public mutating func clear() {
        strokes.removeAll()
    }

    /// Shows the other canvas with its own strokes; the strokes of the canvas that was
    /// visible are kept for when it comes back (DRAW-04, #297).
    public mutating func setBackground(_ newBackground: CanvasBackground) {
        guard newBackground != background else { return }
        swap(&strokes, &hiddenStrokes)
        background = newBackground
    }
}

extension PageDrawing: Codable {
    private enum CodingKeys: String, CodingKey {
        case strokes, background, hiddenStrokes
    }

    /// `hiddenStrokes` is optional, so drawings from versions before 2.1 (for example sent by
    /// a remote host) still decode.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        strokes = try container.decode([DrawingStroke].self, forKey: .strokes)
        background = try container.decode(CanvasBackground.self, forKey: .background)
        hiddenStrokes = try container.decodeIfPresent([DrawingStroke].self, forKey: .hiddenStrokes) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(strokes, forKey: .strokes)
        try container.encode(background, forKey: .background)
        if !hiddenStrokes.isEmpty {
            try container.encode(hiddenStrokes, forKey: .hiddenStrokes)
        }
    }
}

/// Maps between a canvas (a view of `canvasWidth` × `canvasHeight`, top-left origin) that
/// shows `section` of a page, and relative page coordinates (DRAW-02). Split notes show half
/// a page; the drawing stays one per page, only the mapping differs.
public struct CanvasMapping: Sendable, Hashable {
    public var section: RelativeRect
    public var canvasWidth: Double
    public var canvasHeight: Double

    public init(section: RelativeRect = .fullPage, canvasWidth: Double, canvasHeight: Double) {
        self.section = section
        self.canvasWidth = canvasWidth
        self.canvasHeight = canvasHeight
    }

    /// Whether points can be mapped; an empty canvas or section has no scale.
    public var isValid: Bool {
        canvasWidth > 0 && canvasHeight > 0 && section.width > 0 && section.height > 0
    }

    public func relative(x: Double, y: Double) -> RelativePoint {
        RelativePoint(
            x: section.x + x / canvasWidth * section.width,
            y: section.y + y / canvasHeight * section.height
        )
    }

    public func canvas(_ point: RelativePoint) -> (x: Double, y: Double) {
        (
            (point.x - section.x) / section.width * canvasWidth,
            (point.y - section.y) / section.height * canvasHeight
        )
    }
}
