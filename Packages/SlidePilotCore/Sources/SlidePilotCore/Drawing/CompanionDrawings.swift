import Foundation

/// The drawings of a document as stored in its companion file (DRAW-07).
///
/// The stored format is defined here on its own, not by the Codable conformances of the
/// drawing model, so it stays stable when the model changes and a `.slidepilot` export
/// (NOTES-11) can carry it as is:
///
/// ```json
/// {"format": "relative-strokes",
///  "pages": [{"page": 0, "background": "white",
///             "strokes": [{"color": [r, g, b, a], "points": [x0, y0, x1, y1, …]},
///                         {"color": [r, g, b, 0], "points": […], "tool": "highlighter"}],
///             "hiddenStrokes": […]}]}
/// ```
///
/// A highlighter stroke (#300) is stored in the same lists with a fully transparent color
/// and the field `tool`. Versions before the highlighter draw it invisibly and keep it when
/// they save; they drop `tool`, and the transparent color then still tells the stroke
/// (`DrawingStroke.init(storedColor:points:toolName:)`; ADR 0012, amendment 2026-12-22).
///
/// `background` is the visible canvas and `strokes` its strokes, as in version 2.0.
/// `hiddenStrokes` (2.1, #297) are the strokes of the other canvas; the field is written
/// only when there are some. Version 2.0 ignores it and shows the visible canvas as before;
/// if it saves the file, only the hidden strokes are lost, which 2.0 would have deleted
/// anyway (ADR 0012, amendment 2026-12-03).
///
/// Points are relative to the displayed page (DRAW-02) and rounded to 1/100 000 of the
/// page, which keeps the file small and is far below a pixel. Pages are in ascending order;
/// empty pages are not stored.
public struct CompanionDrawings: Sendable, Equatable {
    /// How the pages are encoded. A new encoding gets a new tag (and a new companion format
    /// version, so older apps never overwrite it).
    public struct Format: RawRepresentable, Codable, Sendable, Hashable {
        public let rawValue: String

        public init(rawValue: String) {
            self.rawValue = rawValue
        }

        /// Strokes as interleaved relative points with an sRGB color, one visible canvas per
        /// page and optionally the strokes of the hidden one.
        public static let relativeStrokes = Format(rawValue: "relative-strokes")
    }

    public enum DecodingError: Error, Equatable {
        case unknownFormat(String)
        case invalidPage(Int)
        case oddPointCount
        case invalidColor
    }

    /// The drawing of each page by page index. Pages without an entry are empty.
    public var pages: [Int: PageDrawing]

    public init(pages: [Int: PageDrawing]) {
        self.pages = pages.filter { !$0.value.isEmpty }
    }

    public var isEmpty: Bool { pages.isEmpty }

    /// Points are stored with this precision (relative to the page).
    static let pointScale = 100_000.0
    /// Color channels are stored with this precision.
    static let colorScale = 10_000.0
}

extension CompanionDrawings: Codable {
    private enum CodingKeys: String, CodingKey {
        case format, pages
    }

    private struct StoredPage: Codable {
        var page: Int
        var background: CanvasBackground
        var strokes: [StoredStroke]
        /// Missing in files of version 2.0 and when the hidden canvas has no strokes.
        var hiddenStrokes: [StoredStroke]?
    }

    private struct StoredStroke: Codable {
        /// Red, green, blue and alpha in sRGB, 0…1.
        var color: [Double]
        /// x0, y0, x1, y1, …
        var points: [Double]
        /// Missing for pen strokes and in files of versions before the highlighter.
        var tool: String?
    }

    /// Strict: drawings that cannot be read fail the companion entry, so a save never
    /// replaces them with nothing (like the notes).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let format = try container.decode(Format.self, forKey: .format)
        guard format == .relativeStrokes else {
            throw DecodingError.unknownFormat(format.rawValue)
        }
        var pages: [Int: PageDrawing] = [:]
        for stored in try container.decode([StoredPage].self, forKey: .pages) {
            guard stored.page >= 0, pages[stored.page] == nil else {
                throw DecodingError.invalidPage(stored.page)
            }
            pages[stored.page] = PageDrawing(
                strokes: try stored.strokes.map(Self.stroke),
                background: stored.background,
                hiddenStrokes: try (stored.hiddenStrokes ?? []).map(Self.stroke)
            )
        }
        self.init(pages: pages)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Format.relativeStrokes, forKey: .format)
        let stored = pages.keys.sorted().compactMap { index -> StoredPage? in
            guard let drawing = pages[index] else { return nil }
            return StoredPage(
                page: index,
                background: drawing.background,
                strokes: drawing.strokes.map(Self.stored),
                hiddenStrokes: drawing.hiddenStrokes.isEmpty ? nil : drawing.hiddenStrokes.map(Self.stored)
            )
        }
        try container.encode(stored, forKey: .pages)
    }

    private static func stroke(_ stored: StoredStroke) throws -> DrawingStroke {
        guard stored.points.count.isMultiple(of: 2) else { throw DecodingError.oddPointCount }
        guard stored.color.count == 4 else { throw DecodingError.invalidColor }
        let color = StrokeColor(red: stored.color[0], green: stored.color[1], blue: stored.color[2], alpha: stored.color[3])
        let points = stride(from: 0, to: stored.points.count, by: 2).map {
            RelativePoint(x: stored.points[$0], y: stored.points[$0 + 1])
        }
        return DrawingStroke(storedColor: color, points: points, toolName: stored.tool)
    }

    private static func stored(_ stroke: DrawingStroke) -> StoredStroke {
        let color = stroke.storedColor
        return StoredStroke(
            color: [color.red, color.green, color.blue, color.alpha].map { rounded($0, colorScale) },
            points: stroke.points.flatMap { [rounded($0.x, pointScale), rounded($0.y, pointScale)] },
            tool: stroke.storedToolName
        )
    }

    private static func rounded(_ value: Double, _ scale: Double) -> Double {
        (value * scale).rounded() / scale
    }
}
